import SwiftUI
import UIKit

/// The phone remote: pick a TV, pair once with its code, then see and change what it's playing.
/// Grown-up profiles only. A kid's phone never shows it.
struct TVRemoteView: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var liveGuide
    @Environment(\.dismiss) private var dismiss
    private var remote: RemoteClient { RemoteClient.shared }

    var body: some View {
        NavigationStack {
            Group {
                switch remote.status {
                case .connected:
                    if let state = remote.state { RemoteNowPlaying(state: state) } else { waiting("Getting what's on…") }
                case .connecting:
                    waiting("Connecting to \(remote.current?.name ?? "the TV")…")
                case .needsCode, .wrongCode:
                    RemotePairing(wrong: remote.status == .wrongCode)
                case .idle, .failed:
                    picker
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .marqueeBackground()
            .navigationTitle(remote.isConnected ? (remote.current?.name ?? "TV") : "TV Remote")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                if remote.current != nil, remote.status != .idle {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Switch TV", systemImage: "tv.and.mediabox") { remote.forgetCurrent() }
                    }
                }
            }
        }
        .tint(Marquee.gold)
        .preferredColorScheme(.dark)
        .task { remote.browse() }
        .overlay(alignment: .bottom) { RemoteNotice() }
    }

    private func waiting(_ words: String) -> some View {
        MiruLoading(words: words)
    }

    private var picker: some View {
        List {
            if case .failed(let reason) = remote.status {
                Section { Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Marquee.gold) }
                    .listRowBackground(Marquee.raised)
            }
            Section {
                if remote.tvs.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Looking for Miru on your TVs…").foregroundStyle(Marquee.faint)
                    }
                }
                ForEach(remote.tvs) { tv in
                    Button { remote.connect(to: tv) } label: {
                        Label(tv.name, systemImage: "appletv.fill").foregroundStyle(.white)
                    }
                }
            } header: {
                Text("TVs with Miru open")
            } footer: {
                Text("Open Miru on the TV. Your phone and the TV need to be on the same Wi-Fi.")
            }
            .listRowBackground(Marquee.raised)
        }
        .scrollContentBackground(.hidden)
    }
}

/// Typing the 4 digits the TV shows.
private struct RemotePairing: View {
    let wrong: Bool
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "appletv.fill").font(.system(size: 54)).foregroundStyle(Marquee.gold)
            Text("Type the code on the TV").font(.title2.weight(.bold)).foregroundStyle(.white)
            Text(wrong ? "That code didn't match. Try again." : "It's in the top corner of the TV. You only do this once.")
                .foregroundStyle(wrong ? Marquee.gold : Marquee.faint)
                .multilineTextAlignment(.center)
            TextField("0000", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .frame(width: 200)
                .padding(.vertical, 10)
                .background(Marquee.raised, in: RoundedRectangle(cornerRadius: 14))
                .focused($focused)
                .onChange(of: code) { _, typed in
                    let digits = String(typed.filter(\.isNumber).prefix(4))
                    if digits != typed { code = digits }
                    if digits.count == 4 {
                        RemoteClient.shared.submit(code: digits)
                        code = ""
                    }
                }
        }
        .padding(30)
        .onAppear { focused = true }
    }
}

/// What the TV is playing, with the buttons to work it.
private struct RemoteNowPlaying: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var liveGuide
    let state: RemoteState
    @State private var scrubbing: Double?
    @State private var editingQueue = false
    private var remote: RemoteClient { RemoteClient.shared }

    var body: some View {
        List {
            Section { header }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            switch state.mode {
            case .video:
                Section { videoControls }
                    .listRowBackground(Color.clear)
                queueSection
            case .live:
                Section { liveControls }
                    .listRowBackground(Color.clear)
                channelSection(state.channels, current: state.channel?.id)
            case .idle:
                Section {
                    Text("Pick something in Miru on this phone and choose Play on TV.")
                        .foregroundStyle(Marquee.faint)
                }
                .listRowBackground(Marquee.raised)
                if state.profile?.kid == false {
                    channelSection(liveGuide.data.channels.map { RemoteChannel(id: $0.id, number: $0.number, name: $0.name) }, current: nil)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(editingQueue ? .active : .inactive))
        .task {
            if state.profile?.kid == false, !liveGuide.loaded { await liveGuide.load(session: session) }
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            if let item = state.item {
                AsyncImage(url: session.api.imageURL(item.thumb, width: 400, height: 600)) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Marquee.raised }
                }
                .frame(width: 150, height: 225)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                Text(item.title).font(.title3.weight(.bold)).foregroundStyle(.white).multilineTextAlignment(.center)
                if let subtitle = item.subtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(Marquee.faint).multilineTextAlignment(.center)
                }
            } else {
                Image(systemName: "appletv.fill").font(.system(size: 54)).foregroundStyle(Marquee.gold).padding(.top, 20)
                Text("Nothing playing").font(.title3.weight(.bold)).foregroundStyle(.white)
            }
            if let profile = state.profile {
                Label(profile.kid ? "\(profile.name)'s profile" : "\(profile.name) on the TV", systemImage: profile.kid ? "figure.and.child.holdinghands" : "person.fill")
                    .font(.footnote)
                    .foregroundStyle(Marquee.faint)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    // MARK: Video

    private var videoControls: some View {
        VStack(spacing: 18) {
            if state.duration > 0 {
                VStack(spacing: 4) {
                    Slider(value: Binding(
                        get: { scrubbing ?? Double(state.position) },
                        set: { scrubbing = $0 }
                    ), in: 0...Double(max(state.duration, 1))) { editing in
                        if !editing, let target = scrubbing {
                            Task { await remote.send(.seekTo(target)); scrubbing = nil }
                        }
                    }
                    HStack {
                        Text(Self.clock(Int(scrubbing ?? Double(state.position))))
                        Spacer()
                        Text("-" + Self.clock(state.duration - Int(scrubbing ?? Double(state.position))))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Marquee.faint)
                }
            }
            HStack {
                control("backward.end.fill", "Start from the beginning") { .startOver }
                Spacer()
                control("gobackward.10", "Back 10 seconds") { .seekBy(-10) }
                Spacer()
                control(state.playing ? "pause.circle.fill" : "play.circle.fill", state.playing ? "Pause" : "Play", size: 58) { .playPause }
                Spacer()
                control("goforward.10", "Forward 10 seconds") { .seekBy(10) }
                Spacer()
                control("forward.end.fill", "Next", enabled: !state.queue.isEmpty) { .next }
            }
            Button(role: .destructive) { Task { await remote.send(.stop) } } label: {
                Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var queueSection: some View {
        Section {
            if state.queue.isEmpty {
                Text("Nothing up next. Long-press anything in Miru and choose Add to TV's Up Next.")
                    .font(.footnote)
                    .foregroundStyle(Marquee.faint)
            }
            ForEach(Array(state.queue.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 12) {
                    AsyncImage(url: session.api.imageURL(item.thumb, width: 120, height: 180)) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else { Marquee.background }
                    }
                    .frame(width: 40, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).foregroundStyle(.white).lineLimit(1)
                        if let subtitle = item.subtitle { Text(subtitle).font(.caption).foregroundStyle(Marquee.faint).lineLimit(1) }
                    }
                }
                .swipeActions {
                    Button("Take Out", role: .destructive) { Task { await remote.send(.queueRemove(index)) } }
                }
                .contextMenu {
                    Button("Play Now", systemImage: "play.fill") { Task { await remote.send(.playItem(item.ratingKey)) } }
                    if index > 0 {
                        Button("Move to Top", systemImage: "arrow.up.to.line") { Task { await remote.send(.queueMove(from: index, to: 0)) } }
                    }
                    Button("Take Out", systemImage: "minus.circle", role: .destructive) { Task { await remote.send(.queueRemove(index)) } }
                }
            }
            .onMove { from, to in
                guard let first = from.first else { return }
                // List gives the spot before the move; the TV wants where it ends up.
                let target = to > first ? to - 1 : to
                Task { await remote.send(.queueMove(from: first, to: target)) }
            }
        } header: {
            HStack {
                Text(state.queue.isEmpty ? "Up Next" : "Up Next (\(state.queue.count))")
                Spacer()
                if state.queue.count > 1 {
                    Button(editingQueue ? "Done" : "Reorder") { editingQueue.toggle() }
                        .font(.footnote.weight(.semibold))
                        .textCase(nil)
                }
            }
        }
        .listRowBackground(Marquee.raised)
    }

    // MARK: Live TV

    private var liveControls: some View {
        HStack(spacing: 18) {
            Button { Task { await remote.send(.channelDown) } } label: {
                Label("Channel Down", systemImage: "chevron.down").frame(maxWidth: .infinity)
            }
            Button { Task { await remote.send(.channelUp) } } label: {
                Label("Channel Up", systemImage: "chevron.up").frame(maxWidth: .infinity)
            }
            Button(role: .destructive) { Task { await remote.send(.stop) } } label: {
                Image(systemName: "stop.fill").accessibilityLabel("Stop")
            }
        }
        .buttonStyle(.bordered)
        .labelStyle(.iconOnly)
        .controlSize(.large)
    }

    private func channelSection(_ channels: [RemoteChannel], current: String?) -> some View {
        Section("Live TV") {
            ForEach(channels) { channel in
                Button { Task { await remote.send(.tune(channel.id)) } } label: {
                    HStack {
                        Text("\(channel.number)").monospacedDigit().foregroundStyle(Marquee.faint).frame(width: 36, alignment: .leading)
                        Text(channel.name).foregroundStyle(.white)
                        Spacer()
                        if channel.id == current { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Marquee.gold) }
                    }
                }
            }
        }
        .listRowBackground(Marquee.raised)
    }

    // MARK: Helpers

    private func control(_ symbol: String, _ label: String, size: CGFloat = 30, enabled: Bool = true, _ command: @escaping () -> RemoteCommand) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await remote.send(command()) }
        } label: {
            Image(systemName: symbol).font(.system(size: size)).foregroundStyle(enabled ? .white : Marquee.faint)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    static func clock(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

/// A message the TV sent back, like "Mia can't watch that". Fades after a few seconds.
struct RemoteNotice: View {
    private var remote: RemoteClient { RemoteClient.shared }

    var body: some View {
        if let notice = remote.notice {
            Text(notice)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.black.opacity(0.85), in: Capsule())
                .padding(.bottom, 30)
                .transition(.opacity)
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation { if remote.notice == notice { remote.notice = nil } }
                }
        }
    }
}

/// The remote button in the grown-up toolbar.
struct TVRemoteButton: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var liveGuide
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Image(systemName: RemoteClient.shared.isConnected ? "appletvremote.gen4.fill" : "appletvremote.gen4")
        }
        .accessibilityLabel("TV Remote")
        .sheet(isPresented: $open) {
            TVRemoteView()
                .environment(session)
                .environment(liveGuide)
        }
    }
}

/// "Play on <TV>" and "Add to TV's Up Next", while this phone is connected to a TV.
/// In every grown-up long-press menu, Continue Watching included.
@MainActor @ViewBuilder
func tvRemoteMenuItems(for item: PlexItem) -> some View {
    let remote = RemoteClient.shared
    if remote.isConnected, item.isPlayable || item.isShow || item.type == "season" {
        let tv = remote.current?.name ?? "TV"
        Button("Play on \(tv)", systemImage: "play.tv") {
            Task { if await remote.send(.playItem(item.ratingKey)) == nil { remote.notice = "Playing on \(tv)" } }
        }
        if item.isPlayable, remote.state?.mode == .video {
            Button("Add to TV's Up Next", systemImage: "text.append") {
                Task { if await remote.send(.queueAdd(item.ratingKey, next: false)) == nil { remote.notice = "Added to Up Next on \(tv)" } }
            }
        }
    }
}

/// The same two for a whole collection or playlist. Add only shows for a TV that can take a list.
@MainActor @ViewBuilder
func tvRemoteMenuItems(forList list: PlexItem) -> some View {
    let remote = RemoteClient.shared
    if remote.isConnected {
        let tv = remote.current?.name ?? "TV"
        Button("Play on \(tv)", systemImage: "play.tv") {
            Task { await sendList(list, .playItem(list.ratingKey), done: "Playing on \(tv)") }
        }
        if remote.addsLists, remote.state?.mode == .video {
            Button("Add to TV's Up Next", systemImage: "text.append") {
                Task { await sendList(list, .queueAdd(list.ratingKey, next: false), done: "Added to Up Next on \(tv)") }
            }
        }
    }
}

@MainActor
private func sendList(_ list: PlexItem, _ command: RemoteCommand, done: String) async {
    let remote = RemoteClient.shared
    let problem = await remote.send(command, patience: 40)
    if problem == nil {
        remote.notice = done
    } else if list.isPlaylist, problem == "Not on the server" || problem?.hasSuffix("can't watch that") == true {
        // Plex keeps playlists per profile, so another profile's TV can't see this one.
        remote.notice = "Playlists belong to one profile. Switch the TV to yours to play this one."
    }
}
