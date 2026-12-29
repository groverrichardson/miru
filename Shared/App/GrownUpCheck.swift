import CryptoKit
import Foundation

/// A grown-up who just passed the check to leave a kid's profile isn't asked again to open their own.
/// That's the only time a passed check carries over: once, for ten seconds, on "Who's watching?".
/// Anywhere else a kid could be the next one to touch the screen.
@MainActor
enum GrownUpCheck {

    /// How long the way from a kid's profile to a grown-up's stays open.
    static let grace: TimeInterval = 10
    /// How long after passing the check leaving still counts as the same visit (the menu is open meanwhile).
    static let menuTime: TimeInterval = 60
    private static var lastPassed: Date?
    private static var leftAt: Date?

    static var isFresh: Bool { isFresh(at: Date()) }

    static func isFresh(at now: Date) -> Bool {
        guard let leftAt else { return false }
        return now.timeIntervalSince(leftAt) < grace
    }

    static func passed(at now: Date = Date()) { lastPassed = now }

    /// A kid's profile was just left for "Who's watching?".
    static func leftAKidsProfile(at now: Date = Date()) {
        leftAt = lastPassed.map { now.timeIntervalSince($0) < menuTime } == true ? now : nil
        lastPassed = nil
    }

    /// A profile opened, so the next grown-up profile asks again.
    static func used() {
        lastPassed = nil
        leftAt = nil
    }

    /// Passcodes are kept as a hash tied to the profile, never as the digits.
    nonisolated static func hash(_ code: String, profile: String) -> String {
        SHA256.hash(data: Data("miru|\(profile)|\(code)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// True when this passcode belongs to any grown-up profile.
    static func matchesAnyGrownUp(_ code: String, rules: RulesStore) -> Bool {
        rules.document.profiles.contains { uuid, profile in
            profile.lock == .passcode && profile.passcodeHash == hash(code, profile: uuid)
        }
    }

    /// Whose passcode it is, by first name. A kid's profile never counts, whatever is set on it.
    static func parent(_ code: String, among users: [PlexHomeUser], isKid: (PlexHomeUser) -> Bool, rules: RulesStore) -> String? {
        let match = users.first { user in
            let profile = rules.rules(for: user.uuid)
            return !isKid(user) && profile.lock == .passcode && profile.passcodeHash == hash(code, profile: user.uuid)
        }
        return match.map { $0.title.split(separator: " ").first.map(String.init) ?? $0.title }
    }

    static func anyPasscode(rules: RulesStore) -> Bool {
        rules.document.profiles.values.contains { $0.lock == .passcode && $0.passcodeHash != nil }
    }
}
