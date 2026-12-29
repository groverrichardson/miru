import Foundation

/// What this app is. The files in this folder stand in for ones that aren't here, so nothing in it may name a real
/// family, server or address.
enum Edition {
    static let isPublic = true
    static let isSmall = false
    /// The bundle ID from Local.xcconfig.
    static let id = Bundle.main.bundleIdentifier ?? "com.example.miru"
    static let name = "Miru"
    /// For the family code's link. Also in project.yml.
    static let scheme = "miru-family"
    /// Whether the app was built with iCloud (MIRU_ICLOUD in Local.xcconfig). Without it, settings stay on the device
    /// and the Kids' Hub goes over the home Wi-Fi only.
    static let hasICloud = Bundle.main.object(forInfoDictionaryKey: "MiruICloud") as? String == "YES"
    static let markColor: UInt32? = 0x2DD4E8
    /// For live channels: which collection of your own clips fills the breaks, by the channel's name.
    static let adCollections: [String: String] = [:]
    /// Weekdays are school days from the first day on. A day off is marked in the hub.
    static let schoolStarts = "2020-01-01"
    /// When the lock on school mornings ends, in minutes after midnight.
    static let leaveAt = 8 * 60
    /// Nothing locks, runs out or hides until a parent turns it on.
    static let rulesOn = false
    static let knownBirthdays: [String: DateComponents] = [:]
    /// Names the kids never see, in any library or podcast. See NeverForKids.
    static let neverForKids: [String] = []
}
