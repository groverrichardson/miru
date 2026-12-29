import SwiftUI

/// "What do you want to watch?" Tap the mic, say it, tap a poster.
struct VoiceSearchView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    /// Left before a found title's page opened by itself.
    @State private var closed = false
    @State private var listener = SpeechListener()
    @State private var results = VoiceSearch.Results()
    @State private var heard = ""
    @State private var thinking = false
    @State private var searched = false
    @State private var wishes: [WishItem] = []
    @State private var selectedWish: WishItem?

    var body: some View {
        KidMetricsReader {
            ZStack(alignment: .topLeading) {
                SkyBackground()
                VStack(spacing: 20) {
                    Spacer(minLength: results.all.isEmpty && wishes.isEmpty ? 40 : 70)
                    if results.all.isEmpty && !wishes.isEmpty {
                        wishGrid
                    } else if results.all.isEmpty {
                        prompt
                    } else {
                        resultsGrid
                    }
                    micButton
                        .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity)
                Button { dismiss() } label: {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 28, weight: .heavy))
                        .foregroundStyle(Color.ink)
                        .frame(width: 64, height: 64)
                        .background(Circle().fill(.white))
                }
                .buttonStyle(BouncyButtonStyle())
                .padding(18)
                .accessibilityLabel("Back")
            }
        }
        .task {
            // Warm the library up, then start listening right away: no extra tap for the kid.
            VoiceSearch.warmUp()
            async let _ = session.loadCatalog()
            await listen()
        }
        .onDisappear {
            closed = true
            listener.cancel()
            Speaker.shared.stop()
        }
    }

    private var prompt: some View {
        Group {
        if thinking {
            MiruLoading(words: shownWords.isEmpty ? headline : "\(headline)\n“\(shownWords)”", font: .kid(26))
        } else {
        VStack(spacing: 18) {
            Spacer()
            Text(headline)
                .font(.kid(34))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            if !shownWords.isEmpty {
                Text("“\(shownWords)”")
                    .font(.kid(24, .semibold))
                    .foregroundStyle(Color.sunshine)
                    .multilineTextAlignment(.center)
            }
            Spacer()
        }
        .padding(.horizontal, 30)
        }
        }
    }

    private var headline: String {
        switch listener.status {
        case .denied: return "A grown-up needs to turn on the microphone in Settings."
        case .unavailable: return "Listening isn't working right now."
        case .gettingReady: return "Get ready…"
        case .listening: return "I'm listening!"
        case .idle:
            if thinking { return "Looking…" }
            if listener.heardNothing { return "I didn't hear you. Try again!" }
            return searched ? "Hmm, I couldn't find that. Try again!" : "What do you want to watch?"
        }
    }

    private var shownWords: String {
        listener.status == .listening ? listener.transcript : heard
    }

    private var resultsGrid: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("“\(heard)”")
                    .font(.kid(22, .semibold))
                    .foregroundStyle(Color.sunshine)
                // Videos get their own wide picture and name, shows and movies their poster and name,
                // so every result says what it is on any screen, from the Duo's outer screen to an iPad.
                if !results.titles.isEmpty { posters(results.titles) }
                if !results.videos.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                        ForEach(results.videos) { item in
                            Button { open(item) } label: { VoiceResultVideo(item: item) }
                                .buttonStyle(BouncyButtonStyle())
                                .contextMenu { startOverItem(item) }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                if !results.moreShows.isEmpty {
                    if !results.titles.isEmpty || !results.videos.isEmpty {
                        Text("More Shows")
                            .font(.kid(24))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                    }
                    posters(results.moreShows)
                }
            }
            .padding(.bottom, 20)
        }
    }

    private func posters(_ items: [PlexItem]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(items) { item in
                Button { open(item) } label: { VoiceResultPoster(item: item) }
                    .buttonStyle(BouncyButtonStyle())
                    .contextMenu { startOverItem(item) }
            }
        }
        .padding(.horizontal, 20)
    }

    /// Nothing at home matched, but Plex knows it: offer to ask for it.
    private var wishGrid: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("We don't have that yet. Want to ask for it?")
                    .font(.kid(24))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 80)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18)], spacing: 22) {
                    ForEach(wishes) { item in
                        Button { selectedWish = item } label: {
                            GeometryReader { proxy in
                                WishPoster(
                                    thumb: item.thumb,
                                    title: item.title,
                                    asked: session.rules.hasAsked(item.guid, profileUUID: session.user.uuid),
                                    width: proxy.size.width
                                )
                            }
                            .aspectRatio(2 / 3, contentMode: .fit)
                        }
                        .buttonStyle(BouncyButtonStyle())
                    }
                }
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 20)
        }
        .sheet(item: $selectedWish) { item in
            WishDetailView(item: item).environment(session)
        }
    }

    private var micButton: some View {
        let listening = listener.status == .listening
        return Button {
            if listener.isOn { listener.stop() } else { Task { await listen() } }
        } label: {
            Image(systemName: listener.status == .gettingReady ? "speaker.wave.2.fill" : listening ? "waveform" : "mic.fill")
                .font(.system(size: 50, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 124, height: 124)
                .background(Circle().fill(listening ? Color.coral : Color.grape))
                .overlay(Circle().stroke(.white, lineWidth: 5))
                .scaleEffect(listening ? 1 + listener.level * 0.35 : 1)
                .animation(.spring(response: 0.2, dampingFraction: 0.5), value: listener.level)
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(listener.isOn ? "Done talking" : "Talk")
    }

    private func listen() async {
        Speaker.shared.stop()
        results = VoiceSearch.Results()
        wishes = []
        await listener.start { words in
            heard = words
            Task { await search(words) }
        }
    }

    private func search(_ words: String) async {
        guard !words.isEmpty else { return }
        thinking = true
        let search = VoiceSearch(session: session)
        let found = await search.results(for: words)
        if found.all.isEmpty { wishes = await search.findWishes(words) }
        thinking = false
        searched = true
        results = found
        if found.all.count == 1, let only = found.all.first {
            Speaker.shared.say(.foundOne)
            // One show or movie: its page opens by itself. A video waits for a tap, or a misheard word would start it.
            if !session.isVideo(only) {
                try? await Task.sleep(for: .seconds(1.4))
                guard !closed, heard == words, !listener.isOn, results.all.map(\.ratingKey) == [only.ratingKey] else { return }
                open(only)
            }
        } else if found.all.isEmpty && !wishes.isEmpty {
            Speaker.shared.say(.notHome)
        } else if found.all.isEmpty {
            Speaker.shared.say(.notFound)
        } else {
            Speaker.shared.say(.foundMany)
        }
    }

    private func open(_ item: PlexItem) {
        // A video plays straight away, the same as tapping it on the Videos page.
        if session.isVideo(item) {
            close { router.playVideo(item, session: session) }
            return
        }
        dismiss()
        router.path.append(item)
    }

    @ViewBuilder
    private func startOverItem(_ item: PlexItem) -> some View {
        if item.isPlayable {
            Button { close { router.play(item, session: session, startOver: true) } } label: { Label("Start from the beginning", systemImage: "arrow.counterclockwise") }
        }
    }

    /// Waits for this screen to finish closing, or the player can't open over it.
    private func close(then play: @escaping @MainActor () -> Void) {
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            play()
        }
    }
}

/// A show or movie found by voice: its poster with the name underneath.
private struct VoiceResultPoster: View {
    let item: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in PosterCard(item: item, width: proxy.size.width) }
                .aspectRatio(2 / 3, contentMode: .fit)
            Text(item.familyTitle)
                .font(.kid(16, .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.familyTitle)
    }
}

/// A video found by voice: its own wide picture with a play badge and its name.
private struct VoiceResultVideo: View {
    let item: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let w = proxy.size.width
                PlexPicture(path: item.thumb ?? item.widePath, width: w, height: w * 9 / 16)
                    .overlay {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: w * 0.18))
                            .foregroundStyle(.white, .black.opacity(0.45))
                            .shadow(radius: 6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            Text(item.title)
                .font(.kid(16, .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Play \(item.title)")
    }
}
