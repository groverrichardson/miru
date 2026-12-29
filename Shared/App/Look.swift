import AVFoundation
import ImageIO
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    // Night-sky backdrop so posters glow, candy colors for everything a kid can press.
    static let skyTop = Color(hex: 0x1B1B5E)
    static let skyBottom = Color(hex: 0x0B0B2B)
    static let panel = Color.white.opacity(0.10)
    static let sunshine = Color(hex: 0xFFC42E)
    static let coral = Color(hex: 0xFF5E5B)
    static let mint = Color(hex: 0x2EE6A8)
    static let skyBlue = Color(hex: 0x3EC5FF)
    static let grape = Color(hex: 0xA06BFF)
    static let bubblegum = Color(hex: 0xFF7EC8)
    static let ink = Color(hex: 0x14143C)
}

extension Font {
    static func kid(_ size: CGFloat, _ weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

/// Season and episode numbers as plain digits. A season named for its year
/// stays "2024", never "2,024" the way a number in a SwiftUI text key reads.
enum SeasonNumber {
    /// What the kids' season button shows. Season 0 is Specials, shown as a star.
    static func label(_ number: Int) -> String { number == 0 ? "★" : String(number) }
    /// What VoiceOver says for that button.
    static func spoken(_ number: Int) -> String { number == 0 ? "Specials" : "Season " + String(number) }
    /// The "S2024 E3" code for an episode.
    static func code(season: Int?, episode: Int?) -> String {
        "S" + String(season ?? 0) + " E" + String(episode ?? 0)
    }
}

/// Stars out of five for a Common Sense score.
struct CommonSenseStars: View {
    let stars: Int
    let color: Color
    let empty: Color

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { n in
                Image(systemName: "star.fill").foregroundStyle(n <= stars ? color : empty)
            }
        }
    }
}

/// Common Sense's age and stars on a kid's title page, big and simple.
struct KidCommonSense: View {
    let score: CommonSense
    let size: CGFloat

    var body: some View {
        HStack(spacing: size * 0.5) {
            Text("Common Sense").font(.kid(size * 0.8, .bold)).foregroundStyle(.white)
            Text(score.ageText)
                .font(.kid(size))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, size * 0.5)
                .padding(.vertical, size * 0.12)
                .background(Capsule().fill(Color.sunshine))
            if let stars = score.stars {
                CommonSenseStars(stars: stars, color: .sunshine, empty: .white.opacity(0.35))
                    .font(.system(size: size * 0.8))
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, size * 0.7)
        .padding(.vertical, size * 0.35)
        .background(Capsule().fill(Color.ink.opacity(0.6)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(score.spoken)
    }
}

struct SkyBackground: View {
    var body: some View {
        LinearGradient(colors: [.skyTop, .skyBottom], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

/// Keeps pictures in memory and on disk so a poster is only downloaded once.
final class PictureCache: @unchecked Sendable {
    static let shared = PictureCache()
    private let memory = NSCache<NSURL, UIImage>()
    private let session: URLSession
    private let lock = NSLock()
    /// Downloads already under way, so two views asking for one picture share a download.
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    private init() {
        // About 120 MB of pictures ready to show; the system trims it when memory is tight.
        memory.totalCostLimit = 120 << 20
        let config = URLSessionConfiguration.default
        // 250 MB on disk keeps the app light; the oldest pictures go first.
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 250 << 20, diskPath: "pictures")
        // Plex picture addresses change when the art changes, so a saved copy is always the right one.
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: config)
    }

    /// Catalog artwork from TMDB often points at the full-size original (several MB).
    /// A 780-pixel-wide copy looks the same on a phone and arrives far sooner.
    static func sized(_ url: URL) -> URL {
        guard url.host?.contains("image.tmdb.org") == true, url.path.contains("/t/p/original/") else { return url }
        return URL(string: url.absoluteString.replacingOccurrences(of: "/t/p/original/", with: "/t/p/w780/")) ?? url
    }

    func ready(_ url: URL) -> UIImage? { memory.object(forKey: Self.sized(url) as NSURL) }

    func image(for original: URL) async -> UIImage? {
        let url = Self.sized(original)
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        lock.lock()
        if let running = inFlight[url] {
            lock.unlock()
            return await running.value
        }
        let task = Task<UIImage?, Never> { [session] in
            guard let (data, _) = try? await session.data(from: url) else { return nil }
            return Self.decode(data)
        }
        inFlight[url] = task
        lock.unlock()
        let image = await task.value
        lock.lock()
        inFlight[url] = nil
        lock.unlock()
        if let image {
            memory.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        }
        return image
    }

    /// Decodes at no more than 1280 pixels on the long side, off the main thread.
    /// Much faster and lighter than decoding a huge original and shrinking it on screen.
    private static func decode(_ data: Data) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let thumbOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1280,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Fetches pictures ahead of time, a few at once. Returns when they're in, or after `limit`.
    func prefetch(_ urls: [URL], limit: Duration = .seconds(2.5)) async {
        let wanted = urls.filter { ready($0) == nil }
        guard !wanted.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withTaskGroup(of: Void.self) { fetches in
                    for url in wanted { fetches.addTask { _ = await self.image(for: url) } }
                }
            }
            group.addTask { try? await Task.sleep(for: limit) }
            // Whichever finishes first: all the pictures, or the time limit.
            await group.next()
            group.cancelAll()
        }
    }
}

/// Picture from the Plex server, sized for the spot it fills.
struct PlexPicture: View {
    @Environment(Session.self) private var session
    @Environment(\.displayScale) private var displayScale
    @Environment(\.pageReadiness) private var page
    let path: String?
    let width: CGFloat
    let height: CGFloat
    var contentMode: ContentMode = .fill
    /// The picture and the address it came from, so a reused view never shows the last address's picture.
    @State private var loaded: (url: URL, image: UIImage)?

    /// The address this picture loads from, so screens can fetch it ahead of time.
    static func url(_ path: String?, width: CGFloat, height: CGFloat, scale: CGFloat, api: PlexServerAPI) -> URL? {
        // Round sizes up to steps of 40 so nearly-equal layouts share one saved picture.
        func step(_ value: CGFloat) -> Int { Int((value * scale / 40).rounded(.up)) * 40 }
        return api.imageURL(path, width: step(width), height: step(height))
    }

    private var url: URL? { Self.url(path, width: width, height: height, scale: displayScale, api: session.api) }

    var body: some View {
        let shown = url.flatMap(PictureCache.shared.ready) ?? (loaded?.url == url ? loaded?.image : nil)
        ZStack {
            if let shown {
                Image(uiImage: shown).resizable().aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                // Only while waiting: title logos have see-through backgrounds, so nothing sits behind a loaded picture.
                Rectangle().fill(Color.panel).transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .task(id: url) {
            guard let url else { return }
            // Already saved (another view or a prefetch got it after this one drew): show it now,
            // or this view would sit on its placeholder until something else redrew it.
            if let saved = PictureCache.shared.ready(url) {
                if loaded?.url != url { loaded = (url, saved) }
                return
            }
            // The page waits for this picture before it shows.
            page?.waitFor(url)
            defer { page?.arrived(url) }
            // One more try after a short wait if the download failed, so a hiccup doesn't leave a grey box.
            var image = await PictureCache.shared.image(for: url)
            if image == nil, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                image = await PictureCache.shared.image(for: url)
            }
            // Kept even if the view moved on meanwhile: it's for this address, and a picture in hand beats a blank.
            guard let image else { return }
            withAnimation(.easeOut(duration: 0.2)) { loaded = (url, image) }
        }
    }
}

struct ProgressStripe: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.55))
                Capsule().fill(Color.sunshine).frame(width: max(10, proxy.size.width * progress))
            }
        }
        .frame(height: 10)
    }
}

/// One voice the device can speak with.
struct VoiceOption: Identifiable, Hashable {
    let id: String
    let name: String
    /// 3 = premium, 2 = enhanced, 1 = the basic built-in voice.
    let tier: Int
    let language: String

    var label: String {
        switch tier {
        case 3: return "\(name) (Premium)"
        case 2: return "\(name) (Enhanced)"
        default: return name
        }
    }

    /// The best-sounding voice for this language: a parent's pick if it is still installed,
    /// otherwise premium before enhanced before basic, and US English before other English.
    static func best(from voices: [VoiceOption], chosenID: String?, language: String = "en-US") -> VoiceOption? {
        if let chosenID, let chosen = voices.first(where: { $0.id == chosenID }) { return chosen }
        let family = String(language.prefix(2))
        return voices
            .filter { $0.language.hasPrefix(family) && !$0.id.contains("eloquence") && !$0.id.contains("speech.synthesis.voice") }
            .max { a, b in
                (a.tier, a.language == language ? 1 : 0) < (b.tier, b.language == language ? 1 : 0)
            }
    }
}

/// Reads text out loud for kids who can't read yet.
@MainActor
final class Speaker {
    static let shared = Speaker()
    private let synthesizer = AVSpeechSynthesizer()
    private static let chosenKey = "voice.identifier"

    /// The voice a parent picked on this device, if any.
    var chosenVoiceID: String? {
        get { UserDefaults.standard.string(forKey: Self.chosenKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.chosenKey) }
    }

    /// English voices installed on this device, best first.
    func installedVoices() -> [VoiceOption] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .map { voice in
                let tier: Int
                switch voice.quality {
                case .premium: tier = 3
                case .enhanced: tier = 2
                default: tier = 1
                }
                return VoiceOption(id: voice.identifier, name: voice.name, tier: tier, language: voice.language)
            }
            .filter { !$0.id.contains("eloquence") && !$0.id.contains("speech.synthesis.voice") }
            .sorted { ($0.tier, $1.name) > ($1.tier, $0.name) }
    }

    var currentVoice: VoiceOption? {
        VoiceOption.best(from: installedVoices(), chosenID: chosenVoiceID)
    }

    /// Reads any words out loud: in the recorded Sparkles voice when there's a clip of exactly these
    /// words, or else in the best voice on this device.
    func say(_ text: String) {
        if let key = SpokenLine.clip(saying: text) { return say(clip: key) }
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        let utterance = AVSpeechUtterance(string: text)
        if let voice = currentVoice {
            utterance.voice = AVSpeechSynthesisVoice(identifier: voice.id)
        }
        // A touch slower than normal for young listeners. Natural pitch sounds best on the better voices.
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        synthesizer.speak(utterance)
    }

    /// Says one of the app's fixed lines: the prerecorded clip when the app has one,
    /// otherwise the device voice reading the same words.
    func say(_ line: SpokenLine) {
        stop()
        if let url = line.recording, let player = try? AVAudioPlayer(contentsOf: url) {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
            clipPlayer = player
            player.play()
        } else {
            say(line.text)
        }
    }

    /// Says a recorded line by its name in VoiceLines, or reads its words when there's no recording.
    func say(clip key: String) {
        stop()
        if let url = Bundle.main.url(forResource: key, withExtension: "mp3"), let player = try? AVAudioPlayer(contentsOf: url) {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
            clipPlayer = player
            player.play()
        } else {
            let text = SpokenLine.text(for: key)
            if !text.isEmpty { say(text) }
        }
    }

    private var clipPlayer: AVAudioPlayer?
    /// Goes up whenever talking stops or something new is said.
    private var turn = 0

    /// Says a line and comes back when it's over. False when something cut it off.
    func sayAndWait(_ line: SpokenLine) async -> Bool {
        say(line)
        let mine = turn
        // Never longer than a fixed line takes, even if the sound system never says it's done.
        for _ in 0..<150 {
            try? await Task.sleep(for: .milliseconds(30))
            guard turn == mine, !Task.isCancelled else { return false }
            if clipPlayer?.isPlaying != true, !synthesizer.isSpeaking { return true }
        }
        return turn == mine
    }

    func stop() {
        turn += 1
        synthesizer.stopSpeaking(at: .immediate)
        clipPlayer?.stop()
        clipPlayer = nil
    }
}

/// The handful of things the app says out loud. The words live in VoiceLines/lines.json so the
/// recording script and the app always agree.
enum SpokenLine: String, CaseIterable {
    case foundOne = "found-one"
    case foundMany = "found-many"
    case notFound = "not-found"
    case notHome = "not-home"
    case asked
    /// Said every time the microphone opens, before it listens.
    case listening
    case didntHear = "didnt-hear"

    private static let words: [String: String] = {
        guard let url = Bundle.main.url(forResource: "lines", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let lines = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return lines
    }()

    var text: String { Self.words[rawValue] ?? "" }

    /// The recorded clip that says these words, whatever the capitals and punctuation.
    static func clip(saying text: String) -> String? { byWords[plain(text)] }

    static func recording(saying text: String) -> URL? {
        clip(saying: text).flatMap { Bundle.main.url(forResource: $0, withExtension: "mp3") }
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    private static let byWords: [String: String] = Dictionary(
        words.filter { Bundle.main.url(forResource: $0.key, withExtension: "mp3") != nil }.map { (plain($0.value), $0.key) },
        uniquingKeysWith: { a, _ in a })

    /// The words of any line in VoiceLines/lines.json, by its name.
    static func text(for key: String) -> String { words[key] ?? "" }

    var recording: URL? { Bundle.main.url(forResource: rawValue, withExtension: "mp3") }
}
