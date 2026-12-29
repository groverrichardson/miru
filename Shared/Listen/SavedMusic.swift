import Foundation

/// A song a kid saved, with enough to show it without asking Apple Music first.
struct SavedSong: Codable, Hashable, Identifiable {
    /// Apple Music catalog id.
    let id: String
    let title: String
    let artist: String
    let artwork: String?
}

/// A kid's own playlist, kept in their Miru profile (not in the device's Apple Music library).
/// On iPhone and iPad these only show now: the kids' music is their Apple Music library (see KidMusic).
struct SongList: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    var songs: [SavedSong] = []
}
