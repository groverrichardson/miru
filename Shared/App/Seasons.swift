import Foundation

/// A time of year worth a themed row on the kids' home screen.
struct Season: Equatable {
    let title: String
    let symbol: String
    /// A collection whose name contains any of these words belongs to the season.
    let keywords: [String]

    func matches(collectionTitle: String) -> Bool {
        let name = collectionTitle.lowercased()
        return keywords.contains { name.contains($0) }
    }

    /// (month, first day, last day) windows, checked in order.
    private static let calendar: [(ClosedRange<Int>, Season)] = [
        (101...107, Season(title: "Happy New Year", symbol: "sparkles", keywords: ["new year"])),
        (201...214, Season(title: "Valentine's Day", symbol: "heart.fill", keywords: ["valentine"])),
        (315...430, Season(title: "Spring & Easter", symbol: "hare.fill", keywords: ["easter", "spring", "bunny"])),
        (620...703, Season(title: "Summer Fun", symbol: "sun.max.fill", keywords: ["summer", "beach", "vacation"])),
        (704...704, Season(title: "Fourth of July", symbol: "fireworks", keywords: ["july", "independence", "america"])),
        (705...831, Season(title: "Summer Fun", symbol: "sun.max.fill", keywords: ["summer", "beach", "vacation"])),
        (1001...1031, Season(title: "Halloween", symbol: "moon.stars.fill", keywords: ["halloween", "spooky", "scary"])),
        (1101...1130, Season(title: "Thanksgiving", symbol: "leaf.fill", keywords: ["thanksgiving", "autumn", "harvest"])),
        (1201...1231, Season(title: "Christmas", symbol: "snowflake", keywords: ["christmas", "xmas", "holiday", "santa", "winter"])),
    ]

    /// True for a collection that is themed for a different time of year than now.
    static func belongsToAnotherSeason(_ collectionTitle: String, current: Season?) -> Bool {
        calendar.map(\.1).contains { $0.title != current?.title && $0.matches(collectionTitle: collectionTitle) }
    }

    static func current(on date: Date = Date(), calendar cal: Calendar = .current) -> Season? {
        let parts = cal.dateComponents([.month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return nil }
        let stamp = month * 100 + day
        return calendar.first { $0.0.contains(stamp) }?.1
    }
}
