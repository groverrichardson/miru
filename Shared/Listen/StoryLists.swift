import Foundation

/// A kid's own list of podcast episodes, mostly for bedtime. It lives in the Kids' Hub's storage, one entry per
/// list, so it reaches the family's other devices and an older Miru that doesn't know it can't lose it.
struct StoryList: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    /// Seconds since 1970, for the order they show in.
    var made: Double = Date().timeIntervalSince1970
    var episodes: [PodcastEpisode] = []

    /// Without anything on the never list. Nothing is deleted.
    var shown: StoryList {
        var copy = self
        copy.episodes = episodes.filter { !NeverForKids.blocks($0.title, $0.showTitle) }
        return copy
    }

    static func freshName(taken: [String]) -> String {
        let base = "My Stories"
        guard taken.contains(base) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) } ?? base
    }
}

extension HubStore {
    func storyKey(_ kid: String, _ list: String) -> String { "story/\(kid)/\(list)" }

    func storyLists(for kid: String) -> [StoryList] {
        (plan.storyLists[kid] ?? []).map(\.shown).sorted { ($0.made, $0.name) < ($1.made, $1.name) }
    }

    /// Makes a list and returns it.
    @discardableResult
    func makeStoryList(named name: String, with episode: PodcastEpisode?, kid: String) -> StoryList {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = StoryList(name: clean.isEmpty ? StoryList.freshName(taken: storyLists(for: kid).map(\.name)) : clean, episodes: episode.map { [$0] } ?? [])
        put(list, for: storyKey(kid, list.id))
        return list
    }

    func changeStoryList(_ id: String, kid: String, _ change: (inout StoryList) -> Void) {
        guard var list = plan.storyLists[kid]?.first(where: { $0.id == id }) else { return }
        change(&list)
        put(list, for: storyKey(kid, id))
    }

    func removeStoryList(_ id: String, kid: String) { remove(storyKey(kid, id)) }

    /// Puts it in, or takes it out if it's there. New ones go on top, where a sleepy kid sees them.
    func toggle(_ episode: PodcastEpisode, inStoryList id: String, kid: String) {
        changeStoryList(id, kid: kid) { list in
            if let at = list.episodes.firstIndex(where: { $0.id == episode.id }) { list.episodes.remove(at: at) } else { list.episodes.insert(episode, at: 0) }
        }
    }

    /// Several at the end, in order, without the ones already in it.
    func add(_ episodes: [PodcastEpisode], toStoryList id: String, kid: String) {
        changeStoryList(id, kid: kid) { list in
            let have = Set(list.episodes.map(\.id))
            list.episodes += episodes.filter { !have.contains($0.id) }
        }
    }

    /// Drags one to another spot. Goes by episode, since the page can leave some out.
    func moveStory(_ moved: PodcastEpisode.ID, before next: PodcastEpisode.ID?, inStoryList id: String, kid: String) {
        changeStoryList(id, kid: kid) { list in
            guard moved != next, let from = list.episodes.firstIndex(where: { $0.id == moved }) else { return }
            let episode = list.episodes.remove(at: from)
            list.episodes.insert(episode, at: next.flatMap { next in list.episodes.firstIndex { $0.id == next } } ?? list.episodes.count)
        }
    }
}
