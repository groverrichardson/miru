import Foundation

/// Wrong passcodes in a row, so nobody gets in by trying them all. Every pad shares one count, and it holds through
/// closing the pad or the app.
struct PasscodeGuesses: Codable, Equatable {
    var wrong = 0
    /// When the wait began and how long it is. Never the moment it ends: with the date wrong for a while (an iPad whose
    /// battery ran empty), that could be months away.
    private(set) var began: Date?
    private(set) var seconds: Double?

    static let allowed = 5
    /// Little kids mash buttons, and this keeps their parents out too.
    static let longest = 300.0

    /// A minute after five wrong ones, then longer each time.
    mutating func missed(at now: Date) {
        wrong += 1
        guard wrong >= Self.allowed else { return }
        began = now
        seconds = min(60 * pow(2, Double(min(wrong - Self.allowed, 10))), Self.longest)
    }

    /// Seconds left to wait. Whatever the clock does, never more than the longest one from this moment: a wait that
    /// began "later than now" means the date was set back, so it starts over from now.
    mutating func wait(at now: Date) -> Int {
        guard let start = began, let kept = seconds else { return 0 }
        let length = min(max(kept, 0), Self.longest)
        if start > now { began = now }
        let left = length - now.timeIntervalSince(began ?? now)
        guard left > 0 else {
            (began, seconds) = (nil, nil)
            return 0
        }
        return Int(left.rounded(.up))
    }

    // MARK: Kept on the device

    private static let key = "passcode.guesses"

    static func load(_ store: UserDefaults = .standard) -> PasscodeGuesses {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode(PasscodeGuesses.self, from: $0) } ?? PasscodeGuesses()
    }

    private func save(_ store: UserDefaults) { store.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    static func waitNow(_ store: UserDefaults = .standard, at now: Date = Date()) -> Int {
        var guesses = load(store)
        let before = guesses, left = guesses.wait(at: now)
        if guesses != before { guesses.save(store) }
        return left
    }

    static func missedNow(_ store: UserDefaults = .standard, at now: Date = Date()) {
        var guesses = load(store)
        guesses.missed(at: now)
        guesses.save(store)
    }

    static func right(_ store: UserDefaults = .standard) { store.removeObject(forKey: key) }
}
