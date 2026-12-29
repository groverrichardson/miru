import Foundation

/// Caption files kept with the video in Plex, so what one device worked out every device gets.
struct PlexCaptionShelf: CaptionShelving {
    /// Reads files. Anybody's sign-in will do.
    let reader: PlexServerAPI
    /// Adds and takes off files. Only the owner's sign-in may. Without it nothing is looked for or kept.
    let owner: PlexServerAPI?

    func lines(of track: CaptionTrack) async -> [SubtitleCue]? {
        guard let url = track.url else { return nil }
        guard let data = try? await URLSession.shared.data(from: url).0 else { return nil }
        return SubtitleParser.parse(String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
    }

    func online(_ job: CaptionJob, fits: @Sendable ([SubtitleCue]) async -> Bool) async -> (track: CaptionTrack, lines: [SubtitleCue])? {
        guard let owner, let item = try? await owner.details(ratingKey: job.ratingKey)?.item else { return nil }
        let target = CaptionMatch.Target(item)
        let kept = Set((item.media.first?.parts.first?.streams ?? []).filter { $0.kind == .subtitle }.compactMap(\.title))
        let found = await owner.onlineSubtitles(ratingKey: job.ratingKey).filter { ($0.codec ?? "srt").lowercased() == "srt" && !kept.contains($0.name) }
        for pick in CaptionMatch.ranked(found, for: target).filter(\.likely).prefix(4) {
            guard !Task.isCancelled else { return nil }
            let saved = await Captions.save(pick.file, ratingKey: job.ratingKey, owner: owner, reader: reader, duration: nil)
            guard let added = saved.added else { continue }
            let track = Self.track(added, api: reader)
            if let lines = await lines(of: track), !lines.isEmpty, await fits(lines) { return (track, lines) }
            _ = await owner.deleteSubtitle(streamID: added.id)
        }
        return nil
    }

    func keep(_ lines: [SubtitleCue], for job: CaptionJob, made: Bool) async {
        guard let owner, !lines.isEmpty, let item = try? await owner.details(ratingKey: job.ratingKey)?.item else { return }
        let length = item.duration ?? Int(job.duration * 1000)
        let old = (item.media.first?.parts.first?.streams ?? []).filter(\.byMiru)
        // Another device may have been quicker. Lined up from a real file stays over made from the speech.
        if old.contains(where: { $0.isFor(milliseconds: length) && (made || $0.isLinedUp) }) { return }
        guard await owner.addSubtitle(ratingKey: job.ratingKey, title: PlexStream.miruTitle(made: made, milliseconds: length), srt: SubtitleParser.srt(lines)) else { return }
        for track in old { _ = await owner.deleteSubtitle(streamID: track.id) }
    }

    static func track(_ stream: PlexStream, api: PlexServerAPI) -> CaptionTrack {
        CaptionTrack(id: stream.id, index: stream.isExternal ? nil : stream.index, url: stream.key.flatMap { api.mediaURL(path: $0) },
                     forced: stream.forced, byMiru: stream.byMiru, downloaded: stream.providerTitle == "OpenSubtitles")
    }
}

extension CaptionJob {
    /// The job for a title, with the owner's list of its tracks when there is one (other profiles don't see all of them).
    init?(_ item: PlexItem, streams: [PlexStream]?, api: PlexServerAPI, chosen: Int? = nil, picked: Bool = false) {
        guard let part = item.media.first?.parts.first, let file = part.key, var url = api.directPlayURL(for: item), let ms = item.duration else { return nil }
        #if DEBUG
        if let stand = ProcessInfo.processInfo.environment["MIRU_DEV_FILE"] { url = URL(fileURLWithPath: stand) }
        #endif
        let usable = (streams ?? item.captionStreams).filter {
            $0.kind == .subtitle && !$0.forced && Captions.textCodecs.contains(($0.codec ?? "").lowercased())
                && ["eng", "en"].contains(($0.languageCode ?? "eng").lowercased())
        }
        self.init(ratingKey: item.ratingKey, file: file, url: url, duration: Double(ms) / 1000,
                  mbps: Double(part.size ?? 0) * 8 / 1000 / Double(max(ms, 1)),
                  tracks: usable.map { PlexCaptionShelf.track($0, api: api) }, chosen: chosen, picked: picked)
    }
}
