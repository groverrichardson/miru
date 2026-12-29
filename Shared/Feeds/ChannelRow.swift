import Foundation

/// One trusted YouTube channel and its videos, newest first.
struct ChannelRow: Identifiable, Hashable {
    let id: String
    let name: String
    let picture: String?
    let videos: [PlexItem]
    /// Set for a topic row (Animals, Quick Ones...), which shows this symbol instead of a channel picture.
    var symbol: String? = nil
}
