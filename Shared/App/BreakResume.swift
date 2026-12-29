import Foundation

/// What a kid was watching when a break started. If the app gets closed before the break is
/// over (swiped away, or a crash), opening it again goes straight back to that spot.
struct BreakResume: Codable, Equatable {
    var profile: String
    var ratingKey: String
    var upNext: [String]
    var seconds: Double
    var savedAt: Date

    static let key = "break.resume"
    /// Older than this, it's a new sitting: start on the home screen as usual.
    static let keepFor: TimeInterval = 3 * 60 * 60

    static func save(_ resume: BreakResume) {
        if let data = try? JSONEncoder().encode(resume) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    /// The saved spot for this profile, if it's recent. Taking it clears it, so it's used once.
    static func take(profile: String, now: Date = Date()) -> BreakResume? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(BreakResume.self, from: data) else { return nil }
        clear()
        guard saved.profile == profile, now.timeIntervalSince(saved.savedAt) < keepFor else { return nil }
        return saved
    }
}
