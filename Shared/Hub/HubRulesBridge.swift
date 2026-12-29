import Foundation

/// Miru's own kid settings (hidden titles, breaks, learning time, birthday) and the kids' asks sync
/// through iCloud, which stops at one Apple Account. The kids' iPads have their own accounts, so the
/// hub carries these across too.
@MainActor
final class HubRulesBridge {
    static let shared = HubRulesBridge()
    private var watching: NSObjectProtocol?
    private weak var rules: RulesStore?
    private var lastSeen = -1

    func start(rules: RulesStore) {
        guard self.rules !== rules else { return }
        self.rules = rules
        if let watching { NotificationCenter.default.removeObserver(watching) }
        watching = NotificationCenter.default.addObserver(forName: RulesStore.changed, object: rules, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.send() }
        }
    }

    /// Call after the hub changed or synced.
    func bothWays() {
        guard HubCloud.shared.family != nil, let rules, lastSeen != HubStore.shared.changes else { return }
        receive(into: rules)
        send()
        lastSeen = HubStore.shared.changes
    }

    private func receive(into rules: RulesStore) {
        for (uuid, theirs) in HubStore.shared.carriedRules { rules.adopt(theirs, for: uuid) }
        for request in HubStore.shared.carriedAsks { rules.adopt(request) }
    }

    private func send() {
        guard HubCloud.shared.family != nil, let rules else { return }
        let store = HubStore.shared
        let kids = Set(store.kids.map(\.id))
        let carried = store.carriedRules
        for (uuid, mine) in rules.document.profiles where kids.contains(uuid) {
            guard let edited = mine.editedAt, edited > (carried[uuid]?.editedAt ?? .distantPast) else { continue }
            store.put(mine, for: "rules/\(uuid)")
        }
        let asks = Dictionary(store.carriedAsks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for request in rules.document.requests where kids.contains(request.profileUUID) && asks[request.id] != request {
            store.put(request, for: "ask/\(request.id)")
        }
    }
}
