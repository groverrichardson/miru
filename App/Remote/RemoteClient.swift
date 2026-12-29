import Foundation
import Network
import Observation

/// The phone side of the phone remote. Finds Miru on the TVs, pairs once with the code the TV
/// shows, then follows what that TV is doing and sends it commands.
@Observable
@MainActor
final class RemoteClient {
    static let shared = RemoteClient()

    struct TV: Identifiable, Hashable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    enum Status: Equatable {
        case idle, connecting, needsCode, wrongCode, connected
        case failed(String)
    }

    private(set) var tvs: [TV] = []
    private(set) var current: TV?
    private(set) var status: Status = .idle
    private(set) var state: RemoteState?
    /// A short message to show for a moment, like a command the TV turned down.
    var notice: String?

    var isConnected: Bool { status == .connected }

    @ObservationIgnored private var phoneName = "Phone"
    @ObservationIgnored private var homeID: String?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var pending: [String: CheckedContinuation<String?, Never>] = [:]
    /// Set while the phone itself is closing the connection, so that isn't shown as a failure.
    @ObservationIgnored private var leaving = false
    @ObservationIgnored private var wantsAutoConnect = false
    /// The family's settings, for TVs that sync them over this connection (Google TV).
    @ObservationIgnored private var rules: RulesStore?
    /// Whether the connected TV said it syncs settings (`features` has "rules" in `welcome`).
    @ObservationIgnored private var syncsRules = false
    /// Whether the connected TV can add a whole collection or playlist to Up Next.
    private(set) var addsLists = false
    @ObservationIgnored private var rulesWatcher: NSObjectProtocol?
    @ObservationIgnored private var pendingRulesSend: Task<Void, Never>?

    let phoneId: String = {
        if let saved = UserDefaults.standard.string(forKey: "remote.phoneId") { return saved }
        let made = UUID().uuidString
        UserDefaults.standard.set(made, forKey: "remote.phoneId")
        return made
    }()

    /// The TV used last, so the phone goes straight back to it.
    private var lastTV: String? {
        get { UserDefaults.standard.string(forKey: "remote.lastTV") }
        set { UserDefaults.standard.set(newValue, forKey: "remote.lastTV") }
    }

    /// Whether this phone has ever paired with a TV. Until then the app doesn't look for TVs on
    /// its own, so the local network question only comes up once someone opens the remote.
    var hasPaired: Bool { lastTV != nil }

    func configure(homeID: String?, phoneName: String, rules: RulesStore? = nil) {
        self.homeID = homeID
        self.phoneName = phoneName
        if let rules, rules !== self.rules {
            self.rules = rules
            if let rulesWatcher { NotificationCenter.default.removeObserver(rulesWatcher) }
            rulesWatcher = NotificationCenter.default.addObserver(forName: RulesStore.changed, object: rules, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.rulesChanged() }
            }
            watchLearningSwitch()
        }
    }

    // MARK: Settings sync (remote-protocol.md, Settings sync v1.1)

    /// A settings change here or from iCloud goes to the TV, a moment later so a burst sends once.
    private func rulesChanged() {
        owed = settingsTVs
        bringToTVs()
        guard syncsRules, status == .connected else { return }
        pendingRulesSend?.cancel()
        pendingRulesSend = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self.sendRules()
        }
    }

    /// Paired TVs that take settings over the Wi-Fi (Google TV), whether or not the remote is open.
    private var settingsTVs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "remote.settingsTVs") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "remote.settingsTVs") }
    }

    /// The ones that haven't answered for the last change yet, like when it was made away from home.
    private var owed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "remote.owedTVs") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "remote.owedTVs") }
    }

    /// Miru came to the front, maybe back on the home Wi-Fi.
    func bringWhatsOwed() { if !owed.isEmpty { bringToTVs() } }

    @ObservationIgnored private var bringing: Task<Void, Never>?

    /// Looks for those TVs for a few seconds, hands each one the settings and hears that it has them. On its own
    /// short connection, so a remote that's in use isn't touched.
    private func bringToTVs() {
        guard !settingsTVs.isEmpty else { return }
        bringing?.cancel()
        bringing = Task { @MainActor in
            // A burst of changes goes once.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let looking = browser == nil
            browse(autoConnect: wantsAutoConnect)
            defer { if looking { stopBrowsing() } }
            var left = settingsTVs
            let change = HubArrivals.shared.last?.at ?? HubStore.shared.newest
            for _ in 0..<24 where !left.isEmpty {
                for tv in tvs where left.contains(tv.id) {
                    left.remove(tv.id)
                    guard let document = rules?.document, let doc = RulesSync.encode(document), let key = Keychain.get(Self.keyName(tv.id)) else { continue }
                    let message = RulesSync.message(doc, educationalMornings: HubCloud.shared.joined ? HubStore.shared.learningSwitch : nil, plex: HubStore.shared.poked)
                    let hello: [String: Any] = ["type": "hello", "v": RemoteProtocol.version, "phoneId": phoneId, "phoneName": phoneName, "home": homeID ?? "", "key": key,
                                                // A TV that lost the key shows no code on the kids' screen because of this.
                                                "quiet": true]
                    if await RulesCourier.bring(message, hello: hello, to: tv.endpoint, url: Self.url) {
                        HubArrivals.shared.television(tv.name, has: change)
                        owed.remove(tv.id)
                    }
                }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
        }
    }

    /// The hub's learning time switch isn't in the rules, so it's watched on its own.
    private func watchLearningSwitch() {
        withObservationTracking {
            _ = (HubCloud.shared.joined, HubStore.shared.learningSwitch, HubStore.shared.poked)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.rulesChanged()
                self?.watchLearningSwitch()
            }
        }
    }

    private func sendRules() {
        guard syncsRules, let connection, status == .connected,
              let document = rules?.document, let doc = RulesSync.encode(document) else { return }
        // Until the hub's settings are on this phone its switch is only a guess, so the TV keeps what it has.
        RemoteProtocol.send(RulesSync.message(doc, educationalMornings: HubCloud.shared.joined ? HubStore.shared.learningSwitch : nil, plex: HubStore.shared.poked), on: connection)
    }

    /// The TV's copy. Newer kids' settings from it are kept here and reach the other Apple devices
    /// through iCloud. Saving then sends the merged copy back, which the TV takes without answering.
    private func received(rules object: Any?) {
        guard syncsRules, let object, let tvDocument = RulesSync.decode(object) else { return }
        rules?.merge(fromTV: tvDocument)
    }

    // MARK: Finding TVs

    func browse(autoConnect: Bool = true) {
        wantsAutoConnect = autoConnect
        guard browser == nil else { connectToLastIfFound(); return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteProtocol.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found: [TV] = results.compactMap { result in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                var id = name
                if case .bonjour(let txt) = result.metadata, let tvId = txt["id"] { id = tvId }
                return TV(id: id, name: name, endpoint: result.endpoint)
            }
            Task { @MainActor in
                guard let self else { return }
                self.tvs = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                self.connectToLastIfFound()
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            Task { @MainActor in
                self?.browser?.cancel()
                self?.browser = nil
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    private func connectToLastIfFound() {
        guard wantsAutoConnect, connection == nil, let lastTV, let tv = tvs.first(where: { $0.id == lastTV }),
              Keychain.get(Self.keyName(tv.id)) != nil else { return }
        connect(to: tv)
    }

    // MARK: Connecting

    func connect(to tv: TV) {
        disconnect()
        leaving = false
        current = tv
        status = .connecting
        state = nil
        // Bonjour names the TV; a plain TCP knock finds its address, and the WebSocket then opens
        // by URL, which is the path WebSocket handshakes are sure to take.
        let probeParameters = NWParameters.tcp
        (probeParameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let probe = NWConnection(to: tv.endpoint, using: probeParameters)
        self.connection = probe
        probe.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.connection === probe else { return }
                switch state {
                case .ready:
                    guard case .hostPort(let host, let port)? = probe.currentPath?.remoteEndpoint,
                          let url = Self.url(host: host, port: port) else {
                        self.status = .failed("Can't reach \(tv.name)")
                        return
                    }
                    probe.stateUpdateHandler = nil
                    probe.cancel()
                    self.open(url, tv: tv)
                case .waiting, .failed:
                    probe.cancel()
                    self.connection = nil
                    self.status = .failed("Can't reach \(tv.name). Is Miru open on it?")
                default: break
                }
            }
        }
        probe.start(queue: .main)
    }

    private static func url(host: NWEndpoint.Host, port: NWEndpoint.Port) -> URL? {
        var text = "\(host)"
        #if DEBUG
        // Simulator tests against a pretend TV on the Mac, which only answers on its own address.
        if let forced = ProcessInfo.processInfo.environment["MIRU_REMOTE_HOST"], !forced.isEmpty { text = forced }
        #endif
        if let scope = text.firstIndex(of: "%") { text = String(text[..<scope]) }
        if text.contains(":") { text = "[\(text)]" }
        return URL(string: "ws://\(text):\(port.rawValue)/")
    }

    private func open(_ url: URL, tv: TV) {
        let connection = NWConnection(to: .url(url), using: RemoteProtocol.parameters())
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                switch state {
                case .ready: self.sayHello(on: connection, tv: tv)
                case .failed, .cancelled: self.lost(connection)
                case .waiting: self.status = .failed("Can't reach \(tv.name). Is Miru open on it?")
                default: break
                }
            }
        }
        connection.start(queue: .main)
        RemoteProtocol.receive(on: connection, handle: { [weak self] object in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                self.handle(object, tv: tv)
            }
        }, ended: { [weak self] in
            Task { @MainActor in self?.lost(connection) }
        })
    }

    func disconnect() {
        leaving = true
        syncsRules = false
        pendingRulesSend?.cancel()
        connection?.cancel()
        connection = nil
        resolvePending("Lost the TV")
        status = .idle
        state = nil
    }

    /// Forgets which TV to go back to, for "switch TV".
    func forgetCurrent() {
        disconnect()
        current = nil
        wantsAutoConnect = false
    }

    private func lost(_ dropped: NWConnection) {
        guard connection === dropped else { return }
        connection = nil
        syncsRules = false
        resolvePending("Lost the TV")
        if !leaving, status != .idle {
            if case .failed = status {} else { status = .failed("Lost the connection to \(current?.name ?? "the TV")") }
        }
    }

    private func sayHello(on connection: NWConnection, tv: TV) {
        var hello: [String: Any] = ["type": "hello", "v": RemoteProtocol.version, "phoneId": phoneId,
                                    "phoneName": phoneName, "home": homeID ?? ""]
        if let key = Keychain.get(Self.keyName(tv.id)) { hello["key"] = key }
        RemoteProtocol.send(hello, on: connection)
    }

    func submit(code: String) {
        guard let connection else { return }
        RemoteProtocol.send(["type": "pair", "code": code], on: connection)
    }

    private func handle(_ object: [String: Any], tv: TV) {
        switch object["type"] as? String {
        case "welcome":
            status = .connected
            lastTV = tv.id
            let features = object["features"] as? [String] ?? []
            syncsRules = features.contains("rules")
            if syncsRules { settingsTVs.insert(tv.id) }
            addsLists = features.contains(RemoteProtocol.listsFeature)
            // The phone sends first. The TV answers with its own copy only if it had newer settings.
            sendRules()
        case "rules":
            received(rules: object["doc"])
        case "pairNeeded":
            status = .needsCode
        case "paired":
            if let key = object["key"] as? String { Keychain.set(key, for: Self.keyName(tv.id)) }
        case "refused":
            switch object["reason"] as? String {
            case "badCode": status = .wrongCode
            case "tooManyTries": status = .needsCode; notice = "Too many tries. The TV has a new code."
            case "otherHome": status = .failed("\(tv.name) is signed in to a different Plex home.")
            default: status = .failed("\(tv.name) said no.")
            }
        case "state":
            if let next = RemoteState(message: object), next != state { state = next }
        case "result":
            guard let id = object["id"] as? String, let waiting = pending.removeValue(forKey: id) else { return }
            let ok = (object["ok"] as? Bool) ?? false
            waiting.resume(returning: ok ? nil : (object["message"] as? String ?? "The TV couldn't do that"))
        default:
            break
        }
    }

    private static func keyName(_ tvId: String) -> String { "remote.tv.\(tvId)" }

    // MARK: Commands

    /// Sends a command and waits for the TV's answer. Nil means it worked; otherwise the reason,
    /// which also shows as a notice. A long playlist takes the TV a while, so its caller waits longer.
    @discardableResult
    func send(_ command: RemoteCommand, patience: Double = 10) async -> String? {
        guard let connection, status == .connected else {
            notice = "Not connected to a TV"
            return notice
        }
        let id = UUID().uuidString
        var message = command.fields
        message["type"] = "command"
        message["id"] = id
        let answer: String? = await withCheckedContinuation { continuation in
            pending[id] = continuation
            RemoteProtocol.send(message, on: connection)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(patience))
                if let waiting = self.pending.removeValue(forKey: id) { waiting.resume(returning: "The TV didn't answer") }
            }
        }
        if let answer { notice = answer }
        return answer
    }

    private func resolvePending(_ reason: String) {
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(returning: reason) }
    }
}
