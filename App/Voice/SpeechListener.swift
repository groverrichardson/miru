import AVFoundation
import Observation
import Speech

/// Listens to the microphone and turns speech into text on the device.
@Observable
@MainActor
final class SpeechListener {
    enum Status: Equatable {
        case idle
        /// Miru is saying "I'm listening!". The microphone isn't on yet, so it never hears itself.
        case gettingReady
        case listening
        case denied
        case unavailable
    }

    private(set) var status: Status = .idle
    private(set) var transcript = ""
    /// The last time ended without a word. Miru said so out loud too.
    private(set) var heardNothing = false
    /// 0...1 loudness, for the bouncing mic.
    private(set) var level: Double = 0

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var onFinish: ((String) -> Void)?

    /// Getting ready or listening: a tap on the mic means stop.
    var isOn: Bool { status == .gettingReady || status == .listening }

    /// A tap on the mic while it's on. Hands back what was heard, or stops before listening began.
    func stop() {
        if status == .listening { finish() } else { cancel() }
    }

    /// Says "I'm listening!", then listens. `onFinish` gets the words once the kid stops talking.
    func start(onFinish: @escaping (String) -> Void) async {
        guard !isOn else { return }
        heardNothing = false
        transcript = ""
        #if DEBUG
        // For testing without a voice: hears these words (MIRU_DEV_SAY="volcano poster"). Empty means silence.
        if let words = ProcessInfo.processInfo.environment["MIRU_DEV_SAY"] {
            guard await greet() else { return }
            self.onFinish = onFinish
            transcript = words
            status = .listening
            restartSilenceTimer(after: 2)
            return
        }
        #endif
        guard await Self.askPermission() else {
            status = .denied
            return
        }
        guard let recognizer, recognizer.isAvailable, !Edition.isPublic || recognizer.supportsOnDeviceRecognition else {
            status = .unavailable
            return
        }
        guard await greet() else { return }
        self.onFinish = onFinish

        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audio.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            // Keep the kid's voice on the device whenever the device can do it.
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                let loudness = Self.loudness(of: buffer)
                Task { @MainActor in self?.level = loudness }
            }
            engine.prepare()
            try engine.start()
            status = .listening

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                Task { @MainActor in
                    guard let self, self.status == .listening else { return }
                    if let text { self.transcript = text }
                    if isFinal || error != nil {
                        self.finish(gaveUp: true)
                    } else {
                        self.restartSilenceTimer()
                    }
                }
            }
            // Give up politely if nothing is said at all.
            restartSilenceTimer(after: 6)
        } catch {
            status = .unavailable
            cleanUp()
        }
    }

    /// Says it out loud and waits for the end. False when the kid tapped the mic again or went back.
    private func greet() async -> Bool {
        status = .gettingReady
        let said = await Speaker.shared.sayAndWait(.listening)
        guard status == .gettingReady else { return false }
        guard said else {
            status = .idle
            return false
        }
        return true
    }

    /// Stops and hands back whatever was heard. `gaveUp`: the kid didn't stop it, it ran out of time.
    func finish(gaveUp: Bool = false) {
        guard status == .listening else { return }
        let heard = transcript
        cleanUp()
        status = .idle
        heardNothing = heard.isEmpty && gaveUp
        if heardNothing { Speaker.shared.say(.didntHear) }
        onFinish?(heard)
        onFinish = nil
    }

    func cancel() {
        let greeting = status == .gettingReady
        onFinish = nil
        if isOn { status = .idle }
        if greeting { Speaker.shared.stop() } else { cleanUp() }
    }

    private func restartSilenceTimer(after seconds: Double = 1.1) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish(gaveUp: true)
        }
    }

    private func cleanUp() {
        silenceTimer?.cancel()
        silenceTimer = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static func askPermission() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    private nonisolated static func loudness(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let rms = sqrt(sum / Float(buffer.frameLength))
        return Double(min(1, rms * 12))
    }
}
