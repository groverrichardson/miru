import Foundation

/// Names the kids never see, anywhere: shows, wishes, podcasts and music.
///
/// To block another name, add one line to `neverForKids` in Shared/Family/Edition.swift. It counts wherever those words stand together in a
/// title, artist, album or podcast name, in any case, so "Dotty" covers "Dotty's Party Time" and not "Pepper".
/// Grown-ups' own pages don't use this list.
enum NeverForKids {
    static let names = Edition.neverForKids

    static func blocks(_ texts: String?..., names: [String] = names) -> Bool {
        let wanted = names.map(TitleMatcher.words).filter { !$0.isEmpty }
        return texts.contains { text in
            guard let text else { return false }
            let said = TitleMatcher.words(text)
            return wanted.contains { name in
                said.indices.contains { said[$0...].starts(with: name) }
            }
        }
    }
}

extension ProfileRules {
    /// What this kid kept, without anything on the list above. Nothing is deleted.
    var shownFavorites: [PodcastEpisode] {
        (podcastFavorites ?? []).filter { !NeverForKids.blocks($0.title, $0.showTitle) }
    }

    var shownSongs: [SavedSong] { Self.shown(savedSongs ?? []) }

    var shownSongLists: [SongList] {
        (songLists ?? []).map { list in
            var copy = list
            copy.songs = Self.shown(list.songs)
            return copy
        }
    }

    private static func shown(_ songs: [SavedSong]) -> [SavedSong] {
        songs.filter { !NeverForKids.blocks($0.title, $0.artist) }
    }
}
