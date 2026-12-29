import AVFoundation
import Speech

/// Turns a piece of sound into words with their times, on this device, with Apple's speech tools.
/// The sound never leaves the device, and there's no microphone in it.
actor SpeechEar {
    static let shared = SpeechEar()
    private static let english = Locale(identifier: "en_US")

    /// Whether this device's chip can do it at all. Quick, for deciding what else to try.
    nonisolated static var mayListen: Bool {
        if Edition.isSmall { return false }
        #if DEBUG
        if heardBefore != nil { return true }
        #endif
        return SpeechTranscriber.isAvailable
    }

    #if DEBUG
    /// For testing where Apple's speech tools don't run, like the simulator: the words of the video, from a file made on
    /// a Mac (MIRU_DEV_HEARD=/path/words.json). Goes with MIRU_DEV_FILE.
    nonisolated static let heardBefore: [HeardWord]? = ProcessInfo.processInfo.environment["MIRU_DEV_HEARD"]
        .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }.flatMap { try? JSONDecoder().decode([HeardWord].self, from: $0) }
    #endif

    enum Readiness: Equatable { case ready, notHere, notYet }
    private var readiness: Readiness?
    private var gettingReady: Task<Readiness, Never>?

    /// Whether this device can listen. Older chips can't. The first time, the system fetches what it needs from Apple.
    func ready() async -> Bool {
        #if DEBUG
        if Self.heardBefore != nil { return true }
        #endif
        if let readiness, readiness != .notYet { return readiness == .ready }
        let task = gettingReady ?? Task { await Self.getReady() }
        gettingReady = task
        let answer = await task.value
        gettingReady = nil
        readiness = answer
        return answer == .ready
    }

    private static func getReady() async -> Readiness {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: english) else { return .notHere }
        let module = transcriber(locale)
        _ = try? await AssetInventory.reserve(locale: locale)
        if await AssetInventory.status(forModules: [module]) != .installed {
            // Nothing to ask for means it's there already.
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) { try await request.downloadAndInstall() }
            } catch { return .notYet }
        }
        return .ready
    }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    /// Half a minute or so at a time. One very long piece came back with only its last few minutes.
    func words(in piece: SoundReader.Piece) async throws -> HeardPiece {
        #if DEBUG
        if let said = Self.heardBefore {
            return HeardPiece(start: piece.start, length: piece.length, words: said.filter { $0.start >= piece.start && $0.start < piece.start + piece.length })
        }
        #endif
        let module = Self.transcriber(Self.english)
        // Below anything the viewer is waiting for.
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .utility, modelRetention: .processLifetime))
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              let buffer = Self.buffer(piece.samples, as: format) else { throw SoundReader.Trouble.broken }
        let listening = Task { () -> [HeardWord] in
            var words: [HeardWord] = []
            for try await result in module.results {
                for run in result.text.runs {
                    let said = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !said.isEmpty, let time = run.audioTimeRange else { continue }
                    words.append(HeardWord(text: said, start: piece.start + time.start.seconds, end: piece.start + time.end.seconds,
                                           confidence: run.transcriptionConfidence ?? 0.5))
                }
            }
            return words
        }
        let input = AsyncStream<AnalyzerInput> { $0.yield(AnalyzerInput(buffer: buffer)); $0.finish() }
        do {
            if let last = try await analyzer.analyzeSequence(input) { try await analyzer.finalizeAndFinish(through: last) } else { await analyzer.cancelAndFinishNow() }
        } catch {
            await analyzer.cancelAndFinishNow()
            listening.cancel()
            throw error
        }
        return HeardPiece(start: piece.start, length: piece.length, words: try await listening.value)
    }

    private static func buffer(_ samples: [Float], as format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let plain = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SoundReader.Piece.rate, channels: 1, interleaved: false),
              let source = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: AVAudioFrameCount(samples.count)), !samples.isEmpty else { return nil }
        source.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        guard format != plain else { return source }
        guard let converter = AVAudioConverter(from: plain, to: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(samples.count) * format.sampleRate / plain.sampleRate) + 4096) else { return nil }
        nonisolated(unsafe) var given = false
        var trouble: NSError?
        converter.convert(to: out, error: &trouble) { _, status in
            guard !given else { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return source
        }
        return trouble == nil && out.frameLength > 0 ? out : nil
    }
}
