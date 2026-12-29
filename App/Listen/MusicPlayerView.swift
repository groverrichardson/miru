import MusicKit
import SwiftUI

/// The big player: the cover large, the title and the normal controls, with Up Next under it on the same page, the
/// same as for podcasts. The big arrow or a pull past the top goes back, and the song keeps playing in the bar.
struct MusicPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    var deck: MusicDeck = .shared
    @Environment(Session.self) private var session: Session?
    private static let night = Color(red: 0.03, green: 0.03, blue: 0.09)
    private static let barHeight: CGFloat = 84

    var body: some View {
        Group {
            if session?.isKid == true {
                kidPlayer
            } else {
                grownUpPlayer
            }
        }
        .background(Self.night.ignoresSafeArea())
        .preferredColorScheme(.dark)
        // Music stopped for something else, so there's nothing left to show here.
        .onChange(of: deck.song == nil) { _, gone in if gone { dismiss() } }
    }

    private var grownUpPlayer: some View {
        GeometryReader { proxy in
            let size = CGSize(width: proxy.size.width, height: proxy.size.height - Self.barHeight), wide = size.width > size.height
            let cover = wide ? min(size.width * 0.4, size.height * 0.72) : min(size.width * 0.78, size.height * 0.48)
            let layout = wide ? AnyLayout(HStackLayout(spacing: size.width * 0.05)) : AnyLayout(VStackLayout(spacing: size.height * 0.035))
            List {
                layout {
                    art(cover)
                    controls(roomy: min(proxy.size.width, proxy.size.height) >= 700)
                        .frame(maxWidth: wide ? size.width * 0.42 : min(560, size.width - 48))
                }
                .frame(maxWidth: .infinity, minHeight: max(260, size.height - 96))
                .listRowInsets(EdgeInsets())
                .listRowBackground(Self.night).listRowSeparator(.hidden)
                Section { upNextRows } header: { UpNextTitle(count: deck.upNext.count) }
            }
            .listStyle(.plain)
            .environment(\.editMode, .constant(.active))
            .listSectionSpacing(0)
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .top, spacing: 0) { topBar }
                .scrollEdgeEffectHidden(true, for: .top)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < -120 } action: { _, pulled in
                if pulled { dismiss() }
            }
        }
    }

    private var kidPlayer: some View {
        KidMetricsReader {
            KidPlayerPage(queue: .music, deck: deck) { size in
                let wide = size.width > size.height
                let cover = wide ? min(size.width * 0.4, size.height * 0.8) : min(size.width * 0.78, size.height * 0.5)
                let layout = wide ? AnyLayout(HStackLayout(spacing: size.width * 0.05)) : AnyLayout(VStackLayout(spacing: size.height * 0.035))
                layout {
                    art(cover)
                    controls(roomy: min(size.width, size.height) >= 500)
                        .frame(maxWidth: wide ? size.width * 0.42 : min(560, size.width - 48))
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
    }

    @ViewBuilder private var upNextRows: some View {
        if deck.upNext.isEmpty {
            Text("Nothing yet. Tap + on any song to add it here.")
                .font(.kid(19, .bold)).foregroundStyle(.white.opacity(0.55)).padding(.vertical, 12)
                .listRowBackground(Self.night).listRowSeparator(.hidden)
        } else {
            ForEach(deck.upNext) { song in
                UpNextLine(title: song.title, from: song.artist, play: { deck.playUpNext(song) },
                           remove: { if let at = deck.upNext.firstIndex(where: { $0.id == song.id }) { deck.removeUpNext(at: [at]) } }) {
                    LibraryArt(artwork: song.artwork, url: song.artworkURL, size: 66, name: song.title, corner: 12)
                }
                .listRowBackground(Self.night)
                .listRowSeparatorTint(.white.opacity(0.12))
            }
            .onMove { deck.moveUpNext(from: $0, to: $1) }
        }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 30, weight: .heavy)).foregroundStyle(Color.ink)
                    .frame(width: 64, height: 64).background(Circle().fill(.white))
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel("Tuck the player away")
            Spacer()
            ListenAirPlayButton(tint: .white).frame(width: 52, height: 52)
                .accessibilityLabel("Play on the Apple TV or another AirPlay speaker")
        }
        .padding(.horizontal, 18)
        .frame(height: Self.barHeight)
        .background(Self.night.ignoresSafeArea())
    }

    private func art(_ size: CGFloat) -> some View {
        LibraryArt(artwork: deck.song?.artwork, url: deck.song?.artworkURL, size: size, name: deck.song?.title ?? "", corner: 30)
            .overlay {
                if deck.isLoading {
                    ZStack {
                        RoundedRectangle(cornerRadius: 30).fill(.black.opacity(0.45))
                        MiruTraceLoader()
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Loading")
                }
            }
            .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
    }

    private func controls(roomy: Bool) -> some View {
        VStack(spacing: roomy ? 24 : 14) {
            VStack(spacing: 6) {
                Text(deck.song?.title ?? "").font(.kid(roomy ? 36 : 26)).foregroundStyle(.white)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                Text(deck.song?.artist ?? "").font(.kid(roomy ? 21 : 16, .bold)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            // The line about a song that won't play takes the place of the time line, so nothing jumps.
            ZStack {
                MusicTimeLine(deck: deck).opacity(deck.cantPlay ? 0 : 1)
                if deck.cantPlay { CantPlayLine() }
            }
            .frame(height: 58)
            HStack(spacing: roomy ? 36 : 24) {
                ControlButton(symbol: "backward.end.fill", size: roomy ? 84 : 64) { deck.previous() }
                MusicPlayPauseButton(deck: deck, size: roomy ? 118 : 88)
                ControlButton(symbol: "forward.end.fill", size: roomy ? 84 : 64) { deck.next() }
                    .disabled(!deck.hasNext)
                    .opacity(deck.hasNext ? 1 : 0.4)
            }
        }
    }
}

struct CantPlayLine: View {
    var body: some View {
        Label("Can’t play that one.", systemImage: "exclamationmark.circle.fill")
            .font(.kid(20)).foregroundStyle(Color.ink)
            .padding(.horizontal, 18).frame(height: 50).background(Capsule().fill(Color.sunshine))
    }
}

/// How far into the song it is. Drag it to move around.
private struct MusicTimeLine: View {
    let deck: MusicDeck
    /// Where a finger has it. The song only moves once they let go.
    @State private var held: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let length = max(deck.duration, 1), at = min(held ?? deck.position(), length)
            VStack(spacing: 2) {
                Slider(value: Binding(get: { at }, set: { held = $0 }), in: 0...length) { holding in
                    if !holding, let to = held {
                        deck.seek(to: to)
                        held = nil
                    }
                }
                .tint(Color.sunshine)
                .disabled(deck.duration <= 0 || deck.isLoading)
                .accessibilityLabel("Place in the song")
                HStack {
                    Text(Self.clock(at))
                    Spacer()
                    if deck.duration > 0 { Text(Self.clock(deck.duration)) }
                }
                .font(.kid(14, .bold)).monospacedDigit().foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    static func clock(_ seconds: Double) -> String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
}

struct MusicPlayPauseButton: View {
    let deck: MusicDeck
    var size: CGFloat = 56

    var body: some View {
        Button { deck.togglePlay() } label: {
            ZStack {
                Circle().fill(.white)
                Image(systemName: deck.isPlaying || deck.isLoading ? "pause.fill" : "play.fill")
                    .font(.system(size: size * 0.42, weight: .heavy)).foregroundStyle(Color.ink)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(deck.isPlaying || deck.isLoading ? "Pause" : "Play")
    }
}

/// The tucked-away music player, the same look as the podcast one. Tap it for the big player.
struct MusicMiniBar: View {
    @Environment(\.kidMetrics) private var metrics
    var deck: MusicDeck = .shared

    var body: some View {
        if let song = deck.song {
            VStack(spacing: 8) {
                if deck.cantPlay { CantPlayLine() }
                HStack(spacing: 12) {
                    Button { deck.showingPlayer = true } label: {
                        HStack(spacing: 12) {
                            LibraryArt(artwork: song.artwork, url: song.artworkURL, size: 58, name: song.title, corner: 10)
                                .overlay {
                                    if deck.isLoading {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.5))
                                            MiruTraceLoader(size: 30)
                                        }
                                    }
                                }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(song.title).font(.kid(18)).foregroundStyle(.white).lineLimit(1)
                                Text(song.artist).font(.kid(13, .bold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open the player, \(song.title)")
                    MusicPlayPauseButton(deck: deck, size: 56)
                    ControlButton(symbol: "forward.end.fill", size: 50) { deck.next() }
                        .disabled(!deck.hasNext)
                        .opacity(deck.hasNext ? 1 : 0.4)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.12, green: 0.1, blue: 0.3).opacity(0.97)))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, metrics.sidePadding)
        }
    }
}

@MainActor
extension View {
    /// Keeps one bar under every page. Music shows there while it's on, a podcast otherwise.
    /// It has its own strip and the pages end above it, because a NavigationStack doesn't pass a
    /// safe area inset on to its pages and the bar would cover the mic and the last row.
    func listenDock(podcasts: Bool, on: Bool = true, deck chosen: MusicDeck? = nil) -> some View {
        let deck = chosen ?? .shared
        let podcast = podcasts && ListenPlayer.shared.current != nil
        return VStack(spacing: 0) {
            self
            if on, deck.song != nil || podcast {
                Group {
                    if deck.song != nil { MusicMiniBar(deck: deck) } else { PodcastMiniBar() }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(Color.skyBottom.ignoresSafeArea(edges: .bottom))
            }
        }
    }

    /// Opens the big player over this screen. `on` is off while another screen covers this one.
    func opensMusicPlayer(on: Bool = true, deck chosen: MusicDeck? = nil) -> some View {
        let deck = chosen ?? .shared
        return fullScreenCover(isPresented: Binding(get: { on && deck.showingPlayer && deck.song != nil }, set: { if !$0, on { deck.showingPlayer = false } })) {
            MusicPlayerView(deck: deck).breakTakeover()
        }
    }
}
