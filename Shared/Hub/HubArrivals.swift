import Foundation
import Observation

/// What a family device has gotten so far. Each one that isn't a parent's writes its own under "seen/<device>".
struct HubSeen: Codable, Equatable {
    /// The kid whose device it is. nil for a TV or a shared iPad.
    var kid: String?
    /// "iPad", "iPhone" or "Apple TV".
    var kind: String
    /// The newest change it has, in the entries' own time (milliseconds since 1970).
    var got: Double
}

/// Tells a parent whether a change arrived, so they never have to walk over and look.
@Observable
@MainActor
final class HubArrivals {
    static let shared = HubArrivals()

    struct Change: Equatable {
        /// The entry's own time. A device that has this much or more has the change.
        var at: Double
        /// Whose devices it's for. nil = everybody's.
        var kid: String?
        var made: Date
    }

    private(set) var last: Change?
    /// Answers straight over the Wi-Fi, which come before the ones through iCloud.
    private var near: [String: HubSeen] = [:]
    /// Google TVs, which aren't in the family's lists. By name, with the last change they answered for.
    private var televisions: [String: Double] = [:]

    /// The settings a kid's device acts on. Check-offs and minutes used aren't news to a parent.
    nonisolated static func counts(_ key: String) -> Bool {
        ["settings", "kid", "rules", "more", "poke", "excuse", "list", "task", "time", "together", "story"].contains(key.split(separator: "/").first.map(String.init) ?? "")
    }

    nonisolated static func kid(in key: String) -> String? {
        let parts = key.split(separator: "/").map(String.init)
        switch parts.first {
        case "kid", "rules", "story": return parts.count > 1 ? parts[1] : nil
        case "more", "excuse": return parts.count > 2 ? parts[2] : nil
        default: return nil
        }
    }

    func made(_ entry: HubEntry) {
        guard Self.counts(entry.key) else { return }
        let kid = Self.kid(in: entry.key), fresh = last.map { Date().timeIntervalSince($0.made) > 3 } ?? true
        // Several at once count as one. For different kids, it's for everybody.
        last = Change(at: max(entry.at, fresh ? 0 : last?.at ?? 0), kid: fresh || last?.kid == kid ? kid : nil, made: Date())
    }

    func answered(_ device: String, _ seen: HubSeen) { if (near[device]?.got ?? 0) <= seen.got { near[device] = seen } }
    func television(_ name: String, has at: Double) { televisions[name] = at }
    func forget() { last = nil }

    /// Every device that isn't a parent's, with the newest answer from either road.
    private func devices(_ store: HubStore) -> [HubSeen] {
        store.seen.merging(near) { a, b in a.got >= b.got ? a : b }.values.map { $0 }
    }

    /// The line on the parent's screen, or nil when there's nothing to say.
    func words(now: Date = Date(), store: HubStore = .shared) -> String? {
        guard let last else { return nil }
        let waited = now.timeIntervalSince(last.made)
        guard waited < 40 else { return nil }
        return Self.words(last, devices: devices(store), televisions: televisions.filter { $0.value >= last.at }.map(\.key).sorted(), names: { store.name(of: $0) }, waited: waited)
    }

    nonisolated static func words(_ change: Change, devices: [HubSeen], televisions: [String] = [], names: (String) -> String, waited: Double) -> String? {
        let wanted = devices.filter { change.kid == nil || $0.kid == nil || $0.kid == change.kid }
        guard !wanted.isEmpty || !televisions.isEmpty else { return nil }
        let there = wanted.filter { $0.got >= change.at }, missing = wanted.filter { $0.got < change.at }
        var parts: [String] = []
        let on = self.names(of: there, names) + televisions
        if !on.isEmpty { parts.append("On " + list(on) + ".") }
        if !missing.isEmpty {
            if waited < 10 {
                parts.append(on.isEmpty ? "Sending…" : "Still sending to \(list(self.names(of: missing, names))).")
            } else {
                let off = self.names(of: missing, names), many = off.count > 1
                let line = list(off)
                parts.append(line.prefix(1).uppercased() + line.dropFirst() + (many ? " don't have Miru open. They get it when it opens." : " doesn't have Miru open. It gets it when it opens."))
            }
        }
        return parts.joined(separator: " ")
    }

    nonisolated private static func names(of devices: [HubSeen], _ names: (String) -> String) -> [String] {
        var seen = Set<String>()
        return devices.map { d in
            guard let kid = d.kid else { return "the \(d.kind)" }
            let name = names(kid)
            return name + (name.hasSuffix("s") ? "' " : "'s ") + d.kind
        }.sorted { ($0.hasPrefix("the ") ? 1 : 0, $0) < ($1.hasPrefix("the ") ? 1 : 0, $1) }.filter { seen.insert($0).inserted }
    }

    nonisolated private static func list(_ parts: [String]) -> String {
        parts.count < 2 ? parts.first ?? "" : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }
}
