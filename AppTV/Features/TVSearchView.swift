import SwiftUI

/// Search by talking. Apple TV does not let apps listen to the microphone, so this uses
/// Apple's own dictation: with the search box open, hold the mic button on the remote
/// and say it. The words land in the box and the app matches them to the library.
struct TVSearchView: View {
    @Environment(Session.self) private var session
    @State private var query = ""
    @State private var results = VoiceSearch.Results()
    @State private var wishes: [WishItem] = []
    @State private var searchedFor = ""
    @State private var thinking = false
    @State private var selectedWish: WishItem?

    @Environment(Router.self) private var router
    private let columns = Array(repeating: GridItem(.fixed(TV.poster), spacing: 50, alignment: .top), count: 6)
    private let videoColumns = Array(repeating: GridItem(.fixed(TV.wide), spacing: 50, alignment: .top), count: 4)

    var body: some View {
        ScrollView {
            VStack(spacing: 34) {
                if thinking {
                    MiruLoading().frame(height: 1)
                } else if !results.all.isEmpty {
                    // Shows and movies get their poster and name, videos their own wide
                    // picture and name, so every result says what it is. Videos play right away.
                    if !results.titles.isEmpty { posters(results.titles) }
                    if !results.videos.isEmpty {
                        LazyVGrid(columns: videoColumns, alignment: .leading, spacing: 56) {
                            ForEach(results.videos) { item in
                                TVPlayCard(item: item, isVideo: true, title: item.title) {
                                    router.playVideo(item, session: session)
                                }
                            }
                        }
                    }
                    if !results.moreShows.isEmpty {
                        if !results.titles.isEmpty || !results.videos.isEmpty {
                            Text("More Shows")
                                .font(.kid(38))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        posters(results.moreShows)
                    }
                } else if !wishes.isEmpty {
                    message("We don't have that yet. Want to ask for it?")
                    LazyVGrid(columns: columns, spacing: 56) {
                        ForEach(wishes) { item in
                            Button { selectedWish = item } label: {
                                TVWishPoster(
                                    thumb: item.thumb,
                                    title: item.title,
                                    asked: session.rules.hasAsked(item.guid, profileUUID: session.user.uuid)
                                )
                            }
                            .buttonStyle(TVFocusStyle())
                        }
                    }
                } else if !searchedFor.isEmpty {
                    message("Hmm, I couldn't find that. Try again!")
                } else {
                    VStack(spacing: 26) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 90, weight: .heavy))
                            .foregroundStyle(.white)
                            .frame(width: 200, height: 200)
                            .background(Circle().fill(LinearGradient(colors: [.coral, .grape], startPoint: .topLeading, endPoint: .bottomTrailing)))
                        // The remote and its mic button. The rest is said out loud.
                        HStack(spacing: 22) {
                            Image(systemName: "appletvremote.gen4.fill").font(.system(size: 76))
                            Image(systemName: "arrow.right").font(.system(size: 34, weight: .heavy)).foregroundStyle(.white.opacity(0.6))
                            Image(systemName: "mic.fill").font(.system(size: 52, weight: .heavy))
                        }
                        .foregroundStyle(.white)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Self.howTo)
                    }
                    .padding(.top, 60)
                    .task {
                        // Not while somebody only passes by on the way to another tab.
                        try? await Task.sleep(for: .seconds(1.5))
                        guard !Task.isCancelled, query.isEmpty else { return }
                        Speaker.shared.say(Self.howTo)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, TV.side)
            .padding(.vertical, 40)
        }
        .searchable(text: $query, prompt: "Say or type a show")
        .onChange(of: query) {
            TVSearchKeyboard.wasUsed = true
            // Their turn to talk.
            Speaker.shared.stop()
        }
        .task(id: query) {
            // Wait for the words to stop changing: dictation lands all at once, typing a letter at a time.
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            await search(query)
        }
        .fullScreenCover(item: $selectedWish) { item in
            TVWishDetail(item: item).environment(session)
        }
        .onDisappear { Speaker.shared.stop() }
    }

    private static let howTo = "What do you want to watch? Hold the microphone button on the remote, and say it."

    private func posters(_ items: [PlexItem]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 56) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 16) {
                    NavigationLink(value: item) { TVPoster(item: item) }
                        .buttonStyle(TVFocusStyle())
                        .tvParentWatchMenu(item)
                    Text(item.familyTitle)
                        .font(.kid(26, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(width: TV.poster, alignment: .topLeading)
                }
            }
        }
    }

    private func message(_ words: String) -> some View {
        Text(words)
            .font(.kid(48))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
    }

    private func search(_ words: String) async {
        let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard said != searchedFor else { return }
        guard said.count >= 2 else {
            results = VoiceSearch.Results()
            wishes = []
            searchedFor = ""
            return
        }
        thinking = true
        let search = VoiceSearch(session: session)
        let found = await search.results(for: said)
        let wishable = found.all.isEmpty ? await search.findWishes(said) : []
        guard !Task.isCancelled else { return }
        results = found
        wishes = wishable
        searchedFor = said
        thinking = false
        if found.all.count == 1 {
            Speaker.shared.say(.foundOne)
        } else if found.all.isEmpty && !wishable.isEmpty {
            Speaker.shared.say(.notHome)
        } else if found.all.isEmpty {
            Speaker.shared.say(.notFound)
        } else {
            Speaker.shared.say(.foundMany)
        }
    }
}
