import Observation
import SwiftUI
import UIKit

/// A subtitle file saved next to a download.
struct SavedSubtitle: Codable, Hashable {
    let fileName: String
    let label: String
    let language: String?
}

/// One movie or episode saved on this device. The file is the server's original, untouched.
struct DownloadRecord: Codable, Identifiable, Hashable {
    enum State: String, Codable { case downloading, done, failed }

    /// The server's ratingKey.
    let id: String
    /// Plex's key for the item, for reporting progress when back online.
    let itemKey: String
    let profile: String
    let kind: String
    let title: String
    let showTitle: String?
    let season: Int?
    let episode: Int?
    let year: Int?
    let summary: String?
    let fileName: String
    let bytes: Int64
    let container: String?
    let videoCodec: String?
    let audioCodec: String?
    let durationMs: Int?
    let addedAt: Date
    var offsetMs: Int
    var received: Int64
    var state: State
    var subtitles: [SavedSubtitle]
    /// Plex's audio and subtitle tracks for the file, with Plex's picks marked, for playing offline.
    var tracks: [SavedTrack]? = nil

    var displayTitle: String { showTitle ?? title }

    var detailLine: String {
        var parts: [String] = []
        if let season, let episode { parts.append("S\(season) E\(episode) · \(title)") } else if let year { parts.append(String(year)) }
        parts.append(bytes.fileSizeText)
        return parts.joined(separator: " · ")
    }

    var fraction: Double { bytes > 0 ? min(1, Double(received) / Double(bytes)) : 0 }

    var playsNatively: Bool {
        PlayerEngineChoice.playsNatively(container: container, video: videoCodec, audio: audioCodec)
    }
}

enum DownloadProblem: LocalizedError {
    case noFile
    case noSpace(needed: Int64, free: Int64)
    case needsPlexPass

    var errorDescription: String? {
        switch self {
        case .noFile: return "The server didn't give a file for this one."
        case .noSpace(let needed, let free):
            return "Not enough room. This needs \(needed.fileSizeText) and the device has \(free.fileSizeText) free."
        case .needsPlexPass: return "Plex keeps downloads for Plex Pass, and this account doesn't have one right now."
        }
    }
}

/// Saves originals from the server in the background, keeps going when the app is closed,
/// and remembers where you stopped watching each one.
@Observable
@MainActor
final class DownloadCenter {
    static let shared = DownloadCenter()
    static let sessionID = Edition.id + ".downloads"

    private(set) var records: [DownloadRecord] = []
    @ObservationIgnored var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let delegate = DownloadDelegate()

    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var folder = base.appending(path: "Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Big video files don't belong in iCloud backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }()

    private static var indexURL: URL { folder.appending(path: "index.json") }

    private init() {
        if let data = try? Data(contentsOf: Self.indexURL),
           let saved = try? JSONDecoder().decode([DownloadRecord].self, from: data) {
            records = saved
        }
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = true
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        // Anything marked as downloading that the system no longer has was lost (the app was force-quit).
        session.getAllTasks { tasks in
            let alive = Set(tasks.compactMap { $0.taskDescription?.split(separator: "|").first.map(String.init) })
            Task { @MainActor in
                let center = DownloadCenter.shared
                for index in center.records.indices where center.records[index].state == .downloading && !alive.contains(center.records[index].id) {
                    center.records[index].state = .failed
                }
                center.save()
            }
        }
    }

    // MARK: Looking things up

    func record(_ ratingKey: String) -> DownloadRecord? { records.first { $0.id == ratingKey } }

    func finished(_ ratingKey: String) -> DownloadRecord? {
        guard let found = record(ratingKey), found.state == .done,
              FileManager.default.fileExists(atPath: fileURL(found).path) else { return nil }
        return found
    }

    var hasFinished: Bool { records.contains { $0.state == .done } }

    func fileURL(_ record: DownloadRecord) -> URL { Self.folder.appending(path: record.fileName) }
    func posterURL(_ record: DownloadRecord) -> URL { Self.folder.appending(path: "\(record.id)-poster.jpg") }
    func subtitleURL(_ subtitle: SavedSubtitle) -> URL { Self.folder.appending(path: subtitle.fileName) }

    var usedBytes: Int64 { records.filter { $0.state == .done }.reduce(0) { $0 + $1.bytes } }

    static var freeBytes: Int64 {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    // MARK: Starting and stopping

    func start(_ wanted: PlexItem, session plex: Session) async throws {
        if let existing = record(wanted.ratingKey), existing.state != .failed { return }
        guard await PlexPass.isActive() else { throw DownloadProblem.needsPlexPass }
        // The full record carries the size and Plex's track picks for this profile.
        let full = (try? await plex.api.details(ratingKey: wanted.ratingKey))?.item ?? wanted
        guard let media = full.media.first, let part = media.parts.first, let url = plex.api.directPlayURL(for: full) else {
            throw DownloadProblem.noFile
        }
        let bytes = part.size ?? 0
        let free = Self.freeBytes
        // Leave a gigabyte spare so the device doesn't run itself out of room.
        if bytes > 0, bytes + 1_000_000_000 > free { throw DownloadProblem.noSpace(needed: bytes, free: free) }

        let ext = (part.container ?? media.container ?? "mp4").lowercased()
        let fileName = "\(full.ratingKey).\(ext)"

        // The poster and any subtitle files next to the video, so everything works offline.
        var record = DownloadRecord(
            id: full.ratingKey, itemKey: full.key, profile: plex.user.uuid, kind: full.type,
            title: full.title, showTitle: full.isEpisode ? full.grandparentTitle : nil,
            season: full.isEpisode ? full.parentIndex : nil, episode: full.isEpisode ? full.index : nil,
            year: full.year, summary: full.summary, fileName: fileName, bytes: bytes,
            container: part.container ?? media.container, videoCodec: media.videoCodec, audioCodec: media.audioCodec,
            durationMs: full.duration, addedAt: Date(), offsetMs: full.viewOffset ?? 0, received: 0,
            state: .downloading, subtitles: [],
            tracks: part.streams.filter { $0.kind == .audio || $0.kind == .subtitle }.map(\.saved)
        )
        records.removeAll { $0.id == record.id }
        records.append(record)
        save()

        if let posterURL = plex.api.imageURL(full.posterPath, width: 400, height: 600),
           let (data, _) = try? await URLSession.shared.data(from: posterURL) {
            try? data.write(to: self.posterURL(record))
        }
        for stream in part.streams where stream.kind == .subtitle && stream.isExternal {
            guard let key = stream.key, let subURL = plex.api.mediaURL(path: key),
                  let (data, _) = try? await URLSession.shared.data(from: subURL) else { continue }
            let codec = (stream.codec ?? "srt").lowercased()
            let saved = SavedSubtitle(fileName: "\(record.id)-\(stream.id).\(codec == "subrip" ? "srt" : codec)", label: stream.label, language: stream.languageCode)
            try? data.write(to: subtitleURL(saved))
            record.subtitles.append(saved)
        }
        update(record.id) { $0.subtitles = record.subtitles }

        let task = session.downloadTask(with: url)
        task.taskDescription = "\(record.id)|\(fileName)"
        if bytes > 0 { task.countOfBytesClientExpectsToReceive = bytes }
        task.resume()
    }

    func cancel(_ id: String) {
        session.getAllTasks { tasks in
            tasks.filter { $0.taskDescription?.hasPrefix(id + "|") == true }.forEach { $0.cancel() }
        }
        remove(id)
    }

    /// Deletes the saved copy (and its poster and subtitles) from this device. The server keeps its file.
    func remove(_ id: String) {
        guard let found = record(id) else { return }
        try? FileManager.default.removeItem(at: fileURL(found))
        try? FileManager.default.removeItem(at: posterURL(found))
        found.subtitles.forEach { try? FileManager.default.removeItem(at: subtitleURL($0)) }
        records.removeAll { $0.id == id }
        save()
    }

    func saveOffset(_ id: String, ms: Int) {
        update(id) { $0.offsetMs = ms }
    }

    // MARK: Called by the download delegate

    fileprivate func progress(_ id: String, received: Int64, expected: Int64) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        // Redraw about once per percent, not on every network packet.
        let old = records[index].fraction
        let total = records[index].bytes > 0 ? records[index].bytes : expected
        if total > 0, Double(received) / Double(total) - old < 0.01, received < total { return }
        records[index].received = received
    }

    fileprivate func finished(id: String, ok: Bool) {
        update(id) { record in
            record.state = ok ? .done : .failed
            if ok { record.received = record.bytes }
        }
    }

    fileprivate func finishBackgroundEvents() {
        backgroundCompletion?()
        backgroundCompletion = nil
    }

    private func update(_ id: String, _ change: (inout DownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        save()
    }

    fileprivate func save() {
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: Self.indexURL, options: .atomic) }
    }
}

/// Receives the system's download news on a background queue and passes it to the center.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private func parts(_ task: URLSessionTask) -> (id: String, file: String)? {
        guard let pieces = task.taskDescription?.split(separator: "|"), pieces.count == 2 else { return nil }
        return (String(pieces[0]), String(pieces[1]))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = parts(downloadTask)?.id else { return }
        Task { @MainActor in DownloadCenter.shared.progress(id, received: totalBytesWritten, expected: totalBytesExpectedToWrite) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let (id, file) = parts(downloadTask) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        // The system deletes the temporary file as soon as this returns, so move it now.
        let destination = DownloadCenter.folder.appending(path: file)
        try? FileManager.default.removeItem(at: destination)
        let moved = (200..<300).contains(status) && (try? FileManager.default.moveItem(at: location, to: destination)) != nil
        Task { @MainActor in DownloadCenter.shared.finished(id: id, ok: moved) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = parts(task)?.id else { return }
        if (error as? URLError)?.code == .cancelled { return }
        Task { @MainActor in DownloadCenter.shared.finished(id: id, ok: false) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in DownloadCenter.shared.finishBackgroundEvents() }
    }
}

// MARK: - Buttons

/// Download, progress, or downloaded, for one movie or episode.
struct DownloadButton: View {
    @Environment(Session.self) private var session
    let item: PlexItem
    var compact = false
    @State private var asking = false
    @State private var problem: String?

    var body: some View {
        let center = DownloadCenter.shared
        Group {
            if let record = center.record(item.ratingKey) {
                switch record.state {
                case .downloading:
                    Button { center.cancel(record.id) } label: {
                        HStack(spacing: 6) {
                            ProgressRing(fraction: record.fraction)
                            Text("\(Int(record.fraction * 100))%").monospacedDigit()
                        }
                    }
                    .accessibilityLabel("Downloading, \(Int(record.fraction * 100)) percent. Tap to stop.")
                case .done:
                    Menu {
                        Button("Remove Download", systemImage: "trash", role: .destructive) { center.remove(record.id) }
                    } label: {
                        Label("Downloaded", systemImage: "checkmark.circle.fill")
                    }
                case .failed:
                    Button { begin() } label: { Label("Try Again", systemImage: "exclamationmark.arrow.circlepath") }
                }
            } else {
                Button { asking = true } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
        }
        .modifier(DownloadButtonLook(compact: compact))
        .confirmationDialog(question, isPresented: $asking, titleVisibility: .visible) {
            Button("Download") { begin() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The original file, full quality. \(DownloadCenter.freeBytes.fileSizeText) free on this device.")
        }
        .alert("Couldn't download", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private var question: String {
        let size = item.media.first?.parts.first?.size.map { " (\($0.fileSizeText))" } ?? ""
        if item.isEpisode, let show = item.grandparentTitle {
            return "Download \(show) S\(item.parentIndex ?? 0) E\(item.index ?? 0)\(size)?"
        }
        return "Download \(item.title)\(size)?"
    }

    private func begin() {
        Task {
            do { try await DownloadCenter.shared.start(item, session: session) } catch { problem = error.localizedDescription }
        }
    }
}

private struct DownloadButtonLook: ViewModifier {
    let compact: Bool
    func body(content: Content) -> some View {
        if compact {
            content
                .font(.caption.weight(.semibold))
                .foregroundStyle(Marquee.gold)
                .buttonStyle(.plain)
                .padding(.top, 2)
        } else {
            content.buttonStyle(MarqueeButtonStyle())
        }
    }
}

struct ProgressRing: View {
    let fraction: Double
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 2.5)
            Circle().trim(from: 0, to: max(0.02, fraction)).stroke(Marquee.gold, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "stop.fill").font(.system(size: 6))
        }
        .frame(width: 18, height: 18)
    }
}

/// "Download Season" for a whole season, or just the unwatched episodes.
struct SeasonDownloadMenu: View {
    @Environment(Session.self) private var session
    let episodes: [PlexItem]
    @State private var pending: [PlexItem] = []
    @State private var asking = false

    var body: some View {
        let missing = episodes.filter { DownloadCenter.shared.record($0.ratingKey) == nil }
        let unwatched = missing.filter { !$0.isWatched }
        if !missing.isEmpty {
            Menu {
                Button("Download Season (\(missing.count))") { ask(missing) }
                if !unwatched.isEmpty, unwatched.count != missing.count {
                    Button("Download Unwatched (\(unwatched.count))") { ask(unwatched) }
                }
            } label: {
                Image(systemName: "arrow.down.circle").font(.title3).foregroundStyle(Marquee.gold)
            }
            .accessibilityLabel("Download episodes")
            .confirmationDialog(question, isPresented: $asking, titleVisibility: .visible) {
                Button("Download \(pending.count) Episodes") {
                    let chosen = pending
                    Task { for episode in chosen { try? await DownloadCenter.shared.start(episode, session: session) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(DownloadCenter.freeBytes.fileSizeText) free on this device.")
            }
        }
    }

    private var question: String {
        let total = pending.compactMap { $0.media.first?.parts.first?.size }.reduce(0, +)
        return total > 0 ? "Download \(pending.count) episodes (\(total.fileSizeText))?" : "Download \(pending.count) episodes?"
    }

    private func ask(_ chosen: [PlexItem]) {
        pending = chosen
        asking = true
    }
}

// MARK: - Downloads tab

struct DownloadsView: View {
    /// True when opened from the profile picker with no server, so there's no profile menu.
    var offline = false

    var body: some View {
        DownloadsList(scrolls: true)
            .navigationTitle("Downloads")
            .marqueeBackground()
            .modifier(OptionalProfileMenu(show: !offline))
    }
}

/// The downloads themselves: in progress, then on this device. Used on its own page offline,
/// and inside the Library tab otherwise.
struct DownloadsList: View {
    @Environment(MarqueeNav.self) private var nav
    /// False inside a page that already scrolls.
    var scrolls = false

    var body: some View {
        let center = DownloadCenter.shared
        let active = center.records.filter { $0.state != .done }.sorted { $0.addedAt > $1.addedAt }
        let saved = center.records.filter { $0.state == .done }.sorted { ($0.displayTitle, $0.season ?? 0, $0.episode ?? 0) < ($1.displayTitle, $1.season ?? 0, $1.episode ?? 0) }
        List {
            if !active.isEmpty {
                Section("In Progress") {
                    ForEach(active) { record in
                        DownloadRow(record: record)
                            .swipeActions { Button("Stop", role: .destructive) { center.cancel(record.id) } }
                    }
                }
            }
            if !saved.isEmpty {
                Section {
                    ForEach(saved) { record in
                        Button { nav.playDownload(record) } label: { DownloadRow(record: record) }
                            .buttonStyle(.plain)
                            .swipeActions { Button("Remove", role: .destructive) { center.remove(record.id) } }
                    }
                } header: {
                    Text("On This Device")
                } footer: {
                    Text("Using \(center.usedBytes.fileSizeText) · \(DownloadCenter.freeBytes.fileSizeText) free. Swipe left to remove one. The server keeps its copy.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(!scrolls)
        .frame(minHeight: scrolls ? nil : CGFloat(max(1, center.records.count)) * 110 + 140)
        .overlay {
            if center.records.isEmpty {
                ContentUnavailableView(
                    "No downloads yet",
                    systemImage: "arrow.down.circle",
                    description: Text("Tap Download on any movie or episode to watch it without the internet.")
                )
            }
        }
    }
}

private struct OptionalProfileMenu: ViewModifier {
    let show: Bool
    func body(content: Content) -> some View {
        if show { content.marqueeProfileMenu() } else { content }
    }
}

private struct DownloadRow: View {
    let record: DownloadRecord

    var body: some View {
        HStack(spacing: 12) {
            LocalPoster(url: DownloadCenter.shared.posterURL(record))
                .frame(width: 54, height: 81)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(record.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Text(record.detailLine).font(.caption).foregroundStyle(Marquee.dim).lineLimit(2)
                switch record.state {
                case .downloading:
                    ProgressView(value: record.fraction).tint(Marquee.gold)
                    Text("\(record.received.fileSizeText) of \(record.bytes.fileSizeText)").font(.caption2).foregroundStyle(Marquee.faint)
                case .failed:
                    Text("Stopped before it finished. Open the title to try again.").font(.caption2).foregroundStyle(.orange)
                case .done:
                    if let duration = record.durationMs, duration > 0, record.offsetMs > 0 {
                        ThinProgress(progress: min(1, Double(record.offsetMs) / Double(duration))).frame(maxWidth: 160)
                    }
                }
            }
            Spacer(minLength: 0)
            if record.state == .done {
                Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Marquee.gold)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

private struct LocalPoster: View {
    let url: URL
    var body: some View {
        if let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Rectangle().fill(Marquee.raised).overlay(Image(systemName: "film").foregroundStyle(Marquee.faint))
        }
    }
}

/// Downloads with no server: reached from the profile picker behind the math lock.
struct OfflineDownloadsScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var nav = MarqueeNav()

    var body: some View {
        @Bindable var nav = nav
        NavigationStack {
            DownloadsView(offline: true)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                }
        }
        .tint(Marquee.gold)
        .environment(nav)
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $nav.playing) { request in
            MarqueePlayer(request: request).environment(nav)
        }
    }
}
