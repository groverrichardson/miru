import CloudKit
#if canImport(UIKit)
import UIKit
#endif
import Foundation
import Observation

/// Who uses this device, which decides what it's told and whether it rings.
enum HubRole: Equatable {
    case parent
    /// A kid's own iPad: their alarms ring here, and kind moments never come here.
    case kid(String)
    /// The TV, or an iPad the family shares.
    case shared
}

/// Carries the hub between the family's devices through Apple's free CloudKit. The records sit in
/// the app's public database, because that's the one place different Apple Accounts can meet without
/// invitations, and every one is locked with the family code (see HubFamily).
@Observable
@MainActor
final class HubCloud {
    static let shared = HubCloud(store: .shared)
    static let containerID = "iCloud." + Edition.id
    static let recordType = "HubEntry"

    enum Status: Equatable {
        case off
        case working
        case upToDate(Date)
        /// Not signed in to iCloud: it can read what others did, but nothing done here goes out.
        case needsAccount
        case failed(String)
    }

    private(set) var status: Status = .off
    private(set) var family: HubFamily?
    private(set) var role: HubRole
    /// This device is in the family, even before the slow key work at launch is done.
    /// The school morning lock and the alarms only run when it is.
    private(set) var joined = false

    private let store: HubStore
    private var transport: HubTransport?
    private let makeTransport: () -> HubTransport
    private var syncing = false
    private var again = false
    private var lastPull: Date?

    /// False in tests, so they never touch this device's real role or family code.
    private let remembers: Bool

    init(store: HubStore, remembers: Bool = true, makeTransport: @escaping () -> HubTransport = HubCloud.usualTransport) {
        self.store = store
        self.remembers = remembers
        self.makeTransport = makeTransport
        let saved = remembers ? UserDefaults.standard.string(forKey: "hub.role") : nil
        #if os(tvOS)
        role = .shared
        #else
        switch saved {
        case "parent": role = .parent
        case let kid? where kid.hasPrefix("kid:"): role = .kid(String(kid.dropFirst(4)))
        default: role = .shared
        }
        #endif
        joined = remembers && Keychain.get("hub.code") != nil
        store.onLocalChange = { [weak self] _ in self?.syncSoon() }
        if remembers { store.onLan = { HubLan.shared.tell($0) } }
    }

    nonisolated static func usualTransport() -> HubTransport {
        if !Edition.hasICloud { return HomeOnlyTransport() }
        return CloudKitTransport()
    }

    var isParent: Bool { role == .parent }
    var kid: String? { if case .kid(let id) = role { return id } else { return nil } }

    func setRole(_ role: HubRole) {
        self.role = role
        switch role {
        case .parent: remember("parent")
        case .shared: remember("shared")
        case .kid(let id):
            remember("kid:" + id)
            store.forgetParentsOnly()
        }
        // A different role is told about different things.
        lastPull = nil
        Task {
            await subscribe()
            await sync()
        }
    }

    private func remember(_ role: String) {
        if remembers { UserDefaults.standard.set(role, forKey: "hub.role") }
    }

    // MARK: The family code

    /// True while somebody looks around the made-up family. Nothing goes out or comes in then.
    private var paused: Bool {
        Sample.isOn
    }

    /// Picks up the saved code. An Apple TV or iPad on a parent's own Apple Account gets it by itself
    /// through iCloud. Making the key is slow, so it happens off the main thread.
    func start() async {
        guard !paused else { return }
        guard family == nil else { return await sync() }
        let cloud = NSUbiquitousKeyValueStore.default
        cloud.synchronize()
        guard let code = Keychain.get("hub.code") ?? cloud.string(forKey: "hub.code") else { return }
        await use(code)
    }

    /// Makes a new family out of what's on this device.
    func createFamily() async {
        guard !paused else { return }
        guard await use(HubFamily.newCode()) else { return }
        store.shareEverything()
        await sync()
    }

    /// Joins the family that has this code. Whatever is here gives way to the family's lists.
    /// Returns false when nothing in the cloud matches it, which means a typo.
    func join(_ typed: String) async throws -> Bool {
        let family = await Task.detached { HubFamily(code: typed) }.value
        guard let family else { return false }
        var found: [HubEntry] = [], trouble: Error?
        do { found = try await makeTransport().pull(family: family, since: nil, parent: false) } catch { trouble = error }
        // The parent's phone is right there, showing the square, so it can hand everything over itself.
        if found.isEmpty { found = await Self.nearby(family) }
        if found.isEmpty, let trouble { throw trouble }
        defer { if !found.isEmpty { store.merge(found) } }
        guard !found.isEmpty else { return false }
        store.startOver()
        await use(family.code)
        return true
    }

    /// Straight to the family's other devices while the app is in front.
    func near(_ inFront: Bool) {
        guard remembers else { return }
        if inFront, let family { HubLan.shared.start(family: family, role: { [weak self] in self?.role ?? .shared }) } else { HubLan.shared.stop() }
    }

    /// What a device of this family on the same Wi-Fi has. Listens on its own, so nothing here changes until it's sure.
    private static func nearby(_ family: HubFamily, for seconds: Double = 12) async -> [HubEntry] {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let asking = HubStore(fileURL: file, device: UUID().uuidString), lan = HubLan(store: asking)
        // Says nothing about itself, like a parent's phone.
        lan.start(family: family, role: { .parent })
        defer { lan.stop() }
        let end = Date().addingTimeInterval(seconds)
        while asking.everything.isEmpty, Date() < end { try? await Task.sleep(for: .milliseconds(200)) }
        return asking.everything
    }

    func leave() {
        if remembers { HubLan.shared.stop() }
        family = nil
        joined = false
        transport = nil
        lastPull = nil
        status = .off
        guard remembers else { return }
        Keychain.set(nil, for: "hub.code")
        NSUbiquitousKeyValueStore.default.removeObject(forKey: "hub.code")
    }

    @discardableResult
    private func use(_ code: String) async -> Bool {
        guard let family = await Task.detached(operation: { HubFamily(code: code) }).value else { return false }
        self.family = family
        joined = true
        transport = makeTransport()
        lastPull = nil
        if remembers {
            Keychain.set(family.code, for: "hub.code")
            // Only a grown-up's devices share the code through their iCloud.
            if kid == nil { NSUbiquitousKeyValueStore.default.set(family.code, forKey: "hub.code") }
        }
        #if canImport(UIKit)
        near(UIApplication.shared.applicationState == .active)
        #endif
        await sync()
        await subscribe()
        return true
    }

    // MARK: Syncing

    /// Sends and fetches now. Calls that overlap run once more afterward instead of side by side.
    func sync() async {
        guard !paused else { return }
        guard let family, let transport else { return }
        guard !syncing else {
            again = true
            return
        }
        syncing = true
        if case .upToDate = status {} else { status = .working }
        repeat {
            again = false
            await syncOnce(family, transport)
        } while again
        syncing = false
    }

    private func syncOnce(_ family: HubFamily, _ transport: HubTransport) async {
        do {
            let started = Date()
            // Five minutes of overlap, so a record saved while the last fetch ran isn't missed.
            let found = try await transport.pull(family: family, since: lastPull?.addingTimeInterval(-300), parent: isParent)
            guard self.family == family else { return }
            store.merge(found)
            lastPull = started
            // So a parent can see it arrived. Theirs is the one asking.
            if remembers, !isParent { store.sayWhatsHere(kid: kid, kind: HubLan.kind) }
            let out = store.entriesToSend().filter { !$0.parentsOnly || isParent }
            if !out.isEmpty {
                do {
                    try await transport.push(out, family: family, tag: { [store] in Self.tag(for: $0, family: family, plan: store.plan) })
                } catch HubTransportError.noAccount {
                    status = .needsAccount
                    return
                }
                store.markSent(out)
            }
            let old = store.expired
            if !old.isEmpty {
                await transport.clear(keys: old, family: family)
                store.markCleared(old)
            }
            status = .upToDate(Date())
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private var soon: Task<Void, Never>?

    /// A moment after a change, so a run of check-offs goes out together.
    func syncSoon() {
        soon?.cancel()
        soon = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            // On its own, so another change can't cancel it halfway.
            Task { await self.sync() }
        }
    }

    /// Keeps up while a screen that needs it is showing. Pushes usually get there first.
    func keepUp(every seconds: Double = 20) async {
        while !Task.isCancelled {
            await sync()
            try? await Task.sleep(for: .seconds(seconds))
        }
    }

    private func subscribe() async {
        guard let family, let transport else { return }
        await transport.subscribe(family: family, role: role, kids: store.kids)
    }

    /// What kind of news an entry is, scrambled, so a parent's phone can be told "Mia finished
    /// something" without the server learning any of it.
    static func tag(for entry: HubEntry, family: HubFamily, plan: HubPlan) -> String {
        let parts = entry.key.split(separator: "/").map(String.init)
        if parts.first == "done", parts.count == 4, let task = plan.tasks[parts[3]],
           plan.state(task, kid: parts[2], day: parts[1]) == .waiting { return family.name("review|" + parts[2]) }
        if parts.first == "task", parts.count == 2, let task = plan.tasks[parts[1]], task.approval == .waiting, let kid = task.addedBy {
            return family.name("asked|" + kid)
        }
        if parts.first == "moreask", parts.count == 3 { return family.name("time|" + parts[2]) }
        // Only the start of a timer from a parent rings the kid's iPad, not every plus and minus.
        if parts.first == "run", parts.count == 2, let run = plan.runs[parts[1]], run.fromParent, run.changes == 0 {
            return family.name("start|" + parts[1])
        }
        return "none"
    }
}

enum HubTransportError: Error { case noAccount }

/// For an app built without iCloud. The family's devices still talk to each other over the home Wi-Fi (HubLan).
struct HomeOnlyTransport: HubTransport {
    func pull(family: HubFamily, since: Date?, parent: Bool) async throws -> [HubEntry] { [] }
    func push(_ entries: [HubEntry], family: HubFamily, tag: (HubEntry) -> String) async throws {}
    func clear(keys: Set<String>, family: HubFamily) async {}
    func subscribe(family: HubFamily, role: HubRole, kids: [HubKid]) async {}
}

/// What the hub needs from the network, so tests can stand in for iCloud.
protocol HubTransport: Sendable {
    func pull(family: HubFamily, since: Date?, parent: Bool) async throws -> [HubEntry]
    func push(_ entries: [HubEntry], family: HubFamily, tag: (HubEntry) -> String) async throws
    func clear(keys: Set<String>, family: HubFamily) async
    func subscribe(family: HubFamily, role: HubRole, kids: [HubKid]) async
}

final class CloudKitTransport: HubTransport, @unchecked Sendable {
    private let container = CKContainer(identifier: HubCloud.containerID)
    private var database: CKDatabase { container.publicCloudDatabase }

    func pull(family: HubFamily, since: Date?, parent: Bool) async throws -> [HubEntry] {
        // Two groups of records: the ones for everybody, and the ones only parents' devices ask for.
        var all = try await fetch(family: family, group: "all", since: since)
        if parent { all += try await fetch(family: family, group: "parents", since: since) }
        return all
    }

    private func fetch(family: HubFamily, group: String, since: Date?) async throws -> [HubEntry] {
        let filed = family.id + "-" + group
        let predicate = since.map { NSPredicate(format: "family == %@ AND modificationDate > %@", filed, $0 as NSDate) }
            ?? NSPredicate(format: "family == %@", filed)
        let query = CKQuery(recordType: HubCloud.recordType, predicate: predicate)
        var found: [HubEntry] = []
        var page = try await database.records(matching: query, desiredKeys: ["box"], resultsLimit: 200)
        while true {
            for (_, result) in page.matchResults {
                guard let box = try? result.get()["box"] as? Data, let data = family.open(box),
                      let entry = try? JSONDecoder().decode(HubEntry.self, from: data) else { continue }
                found.append(entry)
            }
            guard let cursor = page.queryCursor else { return found }
            page = try await database.records(continuingMatchFrom: cursor, desiredKeys: ["box"], resultsLimit: 200)
        }
    }

    func push(_ entries: [HubEntry], family: HubFamily, tag: (HubEntry) -> String) async throws {
        guard try await container.accountStatus() == .available else { throw HubTransportError.noAccount }
        // Only a record's creator may change it, so each Apple Account keeps its own copy of a key and
        // the newest copy wins when they're read.
        let owner = try await container.userRecordID().recordName
        let records = entries.compactMap { entry -> CKRecord? in
            guard let data = try? JSONEncoder().encode(entry), let box = family.seal(data) else { return nil }
            let record = CKRecord(recordType: HubCloud.recordType, recordID: CKRecord.ID(recordName: family.name(entry.key + "|" + owner)))
            record["family"] = family.id + "-" + (entry.parentsOnly ? "parents" : "all")
            record["tag"] = tag(entry)
            record["box"] = box
            return record
        }
        for start in stride(from: 0, to: records.count, by: 200) {
            let batch = Array(records[start..<min(start + 200, records.count)])
            let result = try await database.modifyRecords(saving: batch, deleting: [], savePolicy: .allKeys, atomically: false)
            for (_, saved) in result.saveResults { _ = try saved.get() }
        }
    }

    /// Deletes this Apple Account's own copies. Another account clears its own.
    func clear(keys: Set<String>, family: HubFamily) async {
        guard let owner = try? await container.userRecordID().recordName else { return }
        let ids = keys.map { CKRecord.ID(recordName: family.name($0 + "|" + owner)) }
        for start in stride(from: 0, to: ids.count, by: 200) {
            _ = try? await database.modifyRecords(saving: [], deleting: Array(ids[start..<min(start + 200, ids.count)]), atomically: false)
        }
    }

    func subscribe(family: HubFamily, role: HubRole, kids: [HubKid]) async {
        #if os(iOS)
        var wanted: [CKSubscription] = []
        // A quiet nudge for every device, so a day off marked on a phone reaches the iPad's alarms.
        let quiet = CKQuerySubscription(recordType: HubCloud.recordType, predicate: NSPredicate(format: "family == %@", family.id + "-all"),
                                        subscriptionID: "hub-all", options: [.firesOnRecordCreation, .firesOnRecordUpdate])
        let silent = CKSubscription.NotificationInfo()
        silent.shouldSendContentAvailable = true
        quiet.notificationInfo = silent
        wanted.append(quiet)
        if role == .parent {
            for kid in kids {
                for (kind, words) in [("review", "\(kid.name) finished something. Take a look?"), ("asked", "\(kid.name) wants to add something to the list."),
                                      ("time", "\(kid.name) is asking for more screen time.")] {
                    let news = CKQuerySubscription(
                        recordType: HubCloud.recordType,
                        predicate: NSPredicate(format: "family == %@ AND tag == %@", family.id + "-all", family.name(kind + "|" + kid.id)),
                        subscriptionID: "hub-\(kind)-\(kid.id)", options: [.firesOnRecordCreation, .firesOnRecordUpdate])
                    let info = CKSubscription.NotificationInfo()
                    info.title = "Kids' Hub"
                    info.alertBody = words
                    info.soundName = "default"
                    // Several check-offs in a row show as one notification.
                    info.collapseIDKey = "tag"
                    news.notificationInfo = info
                    wanted.append(news)
                }
            }
        }
        if case .kid(let id) = role {
            // A parent started a chore timer from their phone, and Miru may be closed.
            let start = CKQuerySubscription(
                recordType: HubCloud.recordType,
                predicate: NSPredicate(format: "family == %@ AND tag == %@", family.id + "-all", family.name("start|" + id)),
                subscriptionID: "hub-start-\(id)", options: [.firesOnRecordCreation, .firesOnRecordUpdate])
            let info = CKSubscription.NotificationInfo()
            info.title = "Miru"
            info.alertBody = "Your timer is starting! Come and see."
            info.soundName = "default"
            start.notificationInfo = info
            wanted.append(start)
        }
        let keep = Set(wanted.map(\.subscriptionID))
        let old = ((try? await database.allSubscriptions()) ?? []).map(\.subscriptionID).filter { $0.hasPrefix("hub-") && !keep.contains($0) }
        _ = try? await database.modifySubscriptions(saving: wanted, deleting: old)
        #endif
    }
}
