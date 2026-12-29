import Foundation

/// What one profile likes, worked out from that profile's own Plex watch history.
/// Nothing leaves the device: it is just counting genres and ratings of what they watched.
struct TasteProfile {
    private(set) var genres: [String: Double] = [:]
    private(set) var ratings: [String: Double] = [:]
    private(set) var historyCount = 0

    /// Used on its own for a brand new profile, and blended in lightly otherwise.
    private static let starter: [String: Double] = ["Animation": 0.3, "Family": 0.3, "Kids": 0.3, "Children": 0.1]

    static func timesWatched(_ item: PlexItem) -> Int {
        item.isShow ? (item.viewedLeafCount ?? 0) : (item.viewCount ?? 0)
    }

    init(history: [PlexItem], now: Date = Date()) {
        var genreTotals: [String: Double] = [:]
        var ratingTotals: [String: Double] = [:]
        for item in history {
            let times = Self.timesWatched(item)
            guard times > 0 else { continue }
            historyCount += 1
            // Watching 60 episodes counts for more than watching 2, but not 30 times more.
            var weight = log(1 + Double(min(times, item.isShow ? 20 : 3)))
            // What they watched this month says more than what they watched last year.
            if let last = item.lastViewedAt, now.timeIntervalSince1970 - Double(last) < 30 * 86400 { weight *= 1.5 }
            for genre in item.genres { genreTotals[genre, default: 0] += weight }
            if let rating = item.contentRating { ratingTotals[rating, default: 0] += weight }
        }
        let genreSum = genreTotals.values.reduce(0, +)
        let ratingSum = ratingTotals.values.reduce(0, +)
        genres = genreSum > 0 ? genreTotals.mapValues { $0 / genreSum } : [:]
        ratings = ratingSum > 0 ? ratingTotals.mapValues { $0 / ratingSum } : [:]
        // With little history the starter tastes carry more of the weight.
        let trust = min(1, Double(historyCount) / 10)
        for (genre, share) in Self.starter {
            genres[genre] = (genres[genre] ?? 0) * trust + share * (1 - trust)
        }
        if trust < 1 { genres = genres.mapValues { $0 } }
    }

    /// Higher = closer to what this profile watches. 0 for a title with no genre in common.
    func score(_ item: PlexItem) -> Double {
        guard !item.genres.isEmpty else { return 0 }
        let genreFit = item.genres.reduce(0) { $0 + (genres[$1] ?? 0) } / Double(item.genres.count).squareRoot()
        // The rating tells a preschool cartoon from one for older kids, which genres alone can't.
        let ratingFit = item.contentRating.flatMap { ratings[$0] } ?? 0
        return genreFit * 0.75 + ratingFit * 0.25
    }

    /// Share of `seed`'s genres that `item` has too.
    static func overlap(_ item: PlexItem, with seed: PlexItem) -> Double {
        guard !seed.genres.isEmpty else { return 0 }
        return Double(Set(item.genres).intersection(seed.genres).count) / Double(Set(seed.genres).count)
    }
}
