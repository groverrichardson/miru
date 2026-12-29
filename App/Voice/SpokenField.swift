import SwiftUI

/// Where a kid puts words in by saying them. Kids never get a keyboard: tap the mic, talk, and the
/// words show up. Tapping the mic again starts over.
struct SpokenField: View {
    /// What it shows before anything is said, like "Say it, like Math page 12".
    let hint: String
    @Binding var text: String
    @State private var listener = SpeechListener()
    @State private var pausedPodcast = false
    /// The one that's listening now. There is only one microphone.
    private static weak var active: SpeechListener?

    private var listening: Bool { listener.status == .listening }

    var body: some View {
        HStack(spacing: 14) {
            Button { listener.isOn ? listener.stop() : listen() } label: {
                HStack(spacing: 14) {
                    Image(systemName: listener.status == .gettingReady ? "speaker.wave.2.fill" : listening ? "waveform" : "mic.fill")
                        .font(.system(size: 24, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(LinearGradient(colors: [.coral, .grape], startPoint: .topLeading, endPoint: .bottomTrailing)))
                        .scaleEffect(listening ? 1 + listener.level * 0.25 : 1)
                        .animation(.spring(response: 0.2, dampingFraction: 0.5), value: listener.level)
                    Text(words)
                        .font(.kid(20, .semibold))
                        .foregroundStyle(text.isEmpty && !listener.isOn ? .secondary : .primary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(listener.isOn ? "Done talking" : listener.status == .idle && !text.isEmpty ? "\(text). Say it again" : words)
            if !text.isEmpty && !listener.isOn {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Erase")
            }
        }
        .onChange(of: listener.status) { _, now in if !listener.isOn, now != .gettingReady { resumePodcast() } }
        .onDisappear {
            listener.cancel()
            resumePodcast()
        }
    }

    private var words: String {
        switch listener.status {
        case .gettingReady: "Get ready…"
        case .listening: listener.transcript.isEmpty ? "I'm listening! Talk now." : listener.transcript
        case .denied: "A grown-up needs to turn on the microphone in Settings."
        case .unavailable: "Listening isn't working right now."
        case .idle: listener.heardNothing ? "I didn't hear you. Try again!" : text.isEmpty ? hint : text
        }
    }

    private func listen() {
        if Self.active !== listener { Self.active?.stop() }
        Self.active = listener
        Speaker.shared.stop()
        // A podcast would talk over the kid, and can't play while the mic is open anyway.
        if ListenPlayer.shared.isPlaying {
            ListenPlayer.shared.pause()
            pausedPodcast = true
        }
        Task {
            await listener.start { heard in
                let said = heard.trimmingCharacters(in: .whitespacesAndNewlines)
                // Nothing heard keeps what was there.
                guard let first = said.first else { return }
                text = first.uppercased() + said.dropFirst()
            }
            if !listener.isOn { resumePodcast() }
        }
    }

    private func resumePodcast() {
        guard pausedPodcast else { return }
        pausedPodcast = false
        if !ListenPlayer.shared.isPlaying { ListenPlayer.shared.togglePlay() }
    }
}
