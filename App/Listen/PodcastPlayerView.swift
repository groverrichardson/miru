import SwiftUI

/// The podcast player, full screen and dark enough for bedtime. The whole page is one list: the player on top,
/// then Up Next. Scroll up and Up Next sticks to the top and fills the screen, scroll down and the player is back
///. The arrow, or a pull past the top, tucks it into the bar at the bottom.
struct PodcastPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Session.self) private var session: Session?
    private var player: ListenPlayer { .shared }
    private static let timerSteps: [Int?] = [nil, 15, 30, 45, 60]
    private static let night = Color(red: 0.03, green: 0.03, blue: 0.09)
    private static let barHeight: CGFloat = 76

    var body: some View {
        KidMetricsReader {
            Group {
                if session?.isKid == true {
                    kidPlayer
                } else {
                    GeometryReader { proxy in
                        List {
                            nowPlaying(CGSize(width: proxy.size.width, height: proxy.size.height - Self.barHeight))
                                .frame(maxWidth: .infinity, minHeight: max(300, proxy.size.height - Self.barHeight - 96))
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Self.night).listRowSeparator(.hidden)
                            Section { upNextRows } header: { UpNextTitle(count: player.upNext.count) }
                        }
                        .listStyle(.plain)
                        // Always movable: every line has its grip.
                        .environment(\.editMode, .constant(.active))
                        .listSectionSpacing(0)
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.visible)
                        .safeAreaInset(edge: .top, spacing: 0) { topBar }
                        .scrollEdgeEffectHidden(true, for: .top)
                        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < -120 } action: { _, pulled in
                            if pulled { dismiss() }
                        }
                    }
                }
            }
            // A little dimmer for a dark room.
            .overlay { Color.black.opacity(0.14).ignoresSafeArea().allowsHitTesting(false) }
        }
        .background(Self.night.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private var kidPlayer: some View {
        KidPlayerPage(queue: .podcasts) { size in nowPlaying(size) }
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        // Taking the last one away leaves nothing to show here.
        .onChange(of: player.current == nil) { _, gone in if gone { dismiss() } }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 26, weight: .heavy))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(.white.opacity(0.14)))
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel("Tuck the player away")
            Spacer()
            sleepButton
            SpeakerButtons(tint: UIColor.white.withAlphaComponent(0.8))
        }
        .padding(.horizontal, 18)
        .frame(height: Self.barHeight)
        .background(Self.night.ignoresSafeArea())
    }

    private var sleepButton: some View {
        Button {
            let set = player.sleepAt == nil ? nil : minutesSet
            let now = Self.timerSteps.firstIndex { $0 == set } ?? 0
            let next = Self.timerSteps[(now + 1) % Self.timerSteps.count]
            minutesSet = next
            player.setSleepTimer(minutes: next)
        } label: {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                HStack(spacing: 6) {
                    Image(systemName: player.sleepAt == nil ? "moon.zzz" : "moon.zzz.fill")
                    Text(sleepLabel).monospacedDigit()
                }
                .font(.kid(19))
                .foregroundStyle(player.sleepAt == nil ? .white.opacity(0.7) : Color.sunshine)
                .padding(.horizontal, 16)
                .frame(height: 52)
                .background(Capsule().fill(.white.opacity(0.1)))
            }
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(player.sleepAt == nil ? "Sleep timer off" : "Sleep timer, \(sleepLabel)")
    }

    @State private var minutesSet: Int?

    private var sleepLabel: String {
        guard let at = player.sleepAt else { return "Off" }
        return "\(max(1, Int((at.timeIntervalSinceNow / 60).rounded(.up)))) min"
    }

    // MARK: The player

    private func nowPlaying(_ size: CGSize) -> some View {
        let wide = size.width > size.height, roomy = min(size.width, size.height) >= 600
        let cover = wide ? min(size.width * 0.38, size.height * 0.66) : min(size.width * 0.74, size.height * 0.44)
        let layout = wide ? AnyLayout(HStackLayout(spacing: size.width * 0.05)) : AnyLayout(VStackLayout(spacing: 26))
        return layout {
            if let current = player.current {
                CoverArt(url: current.artwork, size: cover, corner: 30).opacity(0.85)
                VStack(spacing: roomy ? 22 : 14) {
                    VStack(spacing: 6) {
                        Text(current.title).font(.kid(roomy ? 32 : 24)).foregroundStyle(.white.opacity(0.92))
                            .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.75)
                        Button { player.open(showOf: current) } label: {
                            Label(current.showTitle, systemImage: "chevron.right").labelStyle(TrailingIcon())
                                .font(.kid(roomy ? 19 : 16, .bold)).foregroundStyle(Color.skyBlue.opacity(0.9)).lineLimit(1).frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("See all of \(current.showTitle)")
                    }
                    PodcastTimeLine()
                    HStack(spacing: roomy ? 28 : 16) {
                        ControlButton(symbol: "backward.end.fill", size: roomy ? 72 : 56) { player.previous() }
                        ControlButton(symbol: "gobackward.15", size: roomy ? 72 : 56) { player.skip(-15) }
                        PlayPauseButton(size: roomy ? 112 : 84)
                        ControlButton(symbol: "forward.end.fill", size: roomy ? 72 : 56) { player.next() }
                    }
                    if player.repeats {
                        Label("Playing my favorites over and over", systemImage: "repeat")
                            .font(.kid(16, .bold)).foregroundStyle(Color.sunshine.opacity(0.8))
                    }
                }
                .frame(maxWidth: wide ? size.width * 0.46 : 600)
            } else {
                Image(systemName: "moon.stars.fill").font(.system(size: 90)).foregroundStyle(.white.opacity(0.5))
                Text("Pick something to listen to!").font(.kid(26)).foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 24)
    }

    // MARK: Up Next

    @ViewBuilder private var upNextRows: some View {
        if player.upNext.isEmpty {
            Text(player.repeats ? "Starts over from the top." : "Nothing yet. Tap + on any episode to add it here.")
                .font(.kid(19, .bold)).foregroundStyle(.white.opacity(0.55))
                .padding(.vertical, 12)
                .listRowBackground(Self.night).listRowSeparator(.hidden)
        } else {
            ForEach(player.upNext) { episode in
                UpNextLine(title: episode.title, from: episode.showTitle, onFrom: { player.open(showOf: episode) },
                           play: { player.playNow(episode) },
                           remove: { if let at = player.upNext.firstIndex(where: { $0.id == episode.id }) { player.removeUpNext(at: [at]) } }) {
                    CoverArt(url: episode.artwork, size: 66, corner: 12)
                }
                .listRowBackground(Self.night)
                .listRowSeparatorTint(.white.opacity(0.12))
            }
            .onMove { player.moveUpNext(from: $0, to: $1) }
        }
    }
}

/// How far into the story it is. Drag it to move around.
private struct PodcastTimeLine: View {
    private var player: ListenPlayer { .shared }
    @State private var held: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let length = max(player.duration, 1), at = min(held ?? player.position(), length)
            VStack(spacing: 2) {
                Slider(value: Binding(get: { at }, set: { held = $0 }), in: 0...length) { holding in
                    guard !holding, let to = held else { return }
                    player.seek(to: to)
                    held = nil
                }
                .tint(.white.opacity(0.6))
                .disabled(player.duration <= 0)
                .accessibilityLabel("Place in the story")
                HStack {
                    Text(Self.clock(at))
                    Spacer()
                    if player.duration > 0 { Text(Self.clock(player.duration)) }
                }
                .font(.kid(14, .bold)).monospacedDigit().foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
