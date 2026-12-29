import SwiftUI

/// The Live TV tab: a cable-style guide. Channels down the side, times across, a line at now.
/// Tap any show to watch that channel live.
struct LiveTVView: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var guide
    @Environment(MarqueeNav.self) private var nav
    @State private var view = Mode.now
    @State private var picturesReady = false

    enum Mode: String, CaseIterable, Identifiable {
        case now = "On Now", guide = "Guide"
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if guide.data.isEmpty {
                if guide.loaded {
                    ContentUnavailableView(
                        "Live TV isn't answering",
                        systemImage: "antenna.radiowaves.left.and.right.slash",
                        description: Text("The guide comes from the Live TV computer. Make sure it's awake, then pull down to try again.")
                    )
                } else {
                    MiruLoading()
                }
            } else {
                VStack(spacing: 0) {
                    if guide.usingSavedCopy {
                        Label("Showing the saved guide. The Live TV computer isn't answering.", systemImage: "clock.arrow.circlepath")
                            .font(.footnote)
                            .foregroundStyle(Marquee.gold)
                            .padding(.vertical, 6)
                    }
                    switch view {
                    case .guide: GuideGrid(onPick: { nav.watching = $0 })
                    case .now: LiveGuideList(onPick: { nav.watching = $0 })
                    }
                }
            }
        }
        .navigationTitle("Live TV")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $view) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
        }
        .marqueeBackground()
        .marqueeProfileMenu()
        .overlay { if !picturesReady && !guide.loaded { MarqueeLoading() } else if !picturesReady && !guide.data.isEmpty { MarqueeLoading() } }
        .refreshable { await guide.load(session: session) }
        .task {
            if !guide.loaded || guide.isStale { await guide.load(session: session) }
            // The guide can be in before the titles are, and the pictures come from the titles.
            await guide.loadTitles(session: session)
            // The first cards' artwork, so the guide opens with pictures in place.
            let now = Date()
            let art = guide.data.channels.prefix(10).compactMap { guide.picture(guide.data.program(on: $0.id, at: now), .card, session: session) }
            let logos = guide.data.channels.compactMap(\.logo)
            await PictureCache.shared.prefetch(art + logos)
            withAnimation(.easeOut(duration: 0.25)) { picturesReady = true }
            // The rest of what's on now, quietly, for scrolling and swiping.
            await PictureCache.shared.prefetch(guide.data.channels.compactMap { guide.picture(guide.data.program(on: $0.id, at: now), .card, session: session) }, limit: .seconds(20))
        }
    }
}

/// Every channel as a big picture card: the show's artwork under a dark wash, the channel,
/// what's on in large type, how far along it is, and what's next. Easy to take in at a glance.
struct LiveGuideList: View {
    @Environment(LiveGuide.self) private var guide
    let onPick: (LiveChannel) -> Void

    var body: some View {
        GeometryReader { space in
            let columns = max(1, Int(space.size.width / 360))
            TimelineView(.periodic(from: .now, by: 30)) { context in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
                        ForEach(guide.data.channels) { channel in
                            Button { onPick(channel) } label: {
                                NowCard(channel: channel,
                                        now: guide.data.program(on: channel.id, at: context.date),
                                        next: guide.data.next(on: channel.id, after: context.date),
                                        date: context.date)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }
}

private struct NowCard: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var guide
    let channel: LiveChannel
    let now: LiveProgram?
    let next: LiveProgram?
    let date: Date

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.overlay { WebPicture(url: guide.picture(now, .card, session: session)) }.clipped()
                .frame(height: 190)
                // Dark enough that the words in front win, light enough to still see the show.
                .overlay(LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    WebPicture(url: channel.logo, contentMode: .fit).frame(width: 54, height: 30)
                    Text("\(channel.number)  \(channel.name)").font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    Spacer()
                }
                Spacer(minLength: 0)
                if let now {
                    Text(now.title).font(.title2.weight(.heavy)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.8)
                    if let detail = now.detail, !detail.isEmpty {
                        Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }
                    ThinProgress(progress: now.progress(at: date))
                }
                if let next {
                    Text("Next \(next.start.formatted(date: .omitted, time: .shortened))  \(next.title)")
                        .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
            }
            .padding(14)
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        // Taps count only on the card you see, not on the parts of the picture cropped away.
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Channel \(channel.number), \(channel.name). Now: \(now?.title ?? "nothing listed")")
    }
}

/// The grid: the channel column stays put while the shows scroll sideways through time.
private struct GuideGrid: View {
    @Environment(LiveGuide.self) private var guide
    let onPick: (LiveChannel) -> Void

    private let pointsPerMinute: CGFloat = 8
    private let rowHeight: CGFloat = 96
    private let channelWidth: CGFloat = 96
    private let hours: Double = 6

    var body: some View {
        GeometryReader { space in
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let windowStart = Self.halfHour(before: context.date)
            let windowEnd = windowStart.addingTimeInterval(hours * 3600)
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 30)
                        ForEach(guide.data.channels) { channel in
                            Button { onPick(channel) } label: {
                                VStack(spacing: 2) {
                                    WebPicture(url: channel.logo, contentMode: .fit).frame(width: 76, height: 44)
                                    Text("\(channel.number)").font(.caption.weight(.bold)).foregroundStyle(Marquee.dim)
                                }
                                .frame(width: channelWidth, height: rowHeight)
                                .background(Marquee.surface)
                                .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 1) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Channel \(channel.number), \(channel.name)")
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        ZStack(alignment: .topLeading) {
                            VStack(alignment: .leading, spacing: 0) {
                                timeHeader(from: windowStart)
                                ForEach(guide.data.channels) { channel in
                                    row(channel, from: windowStart, to: windowEnd, now: context.date)
                                }
                            }
                            // The red line at now.
                            Rectangle()
                                .fill(.red)
                                .frame(width: 2)
                                .frame(height: 30 + rowHeight * CGFloat(guide.data.channels.count))
                                .offset(x: x(of: context.date, from: windowStart))
                                .allowsHitTesting(false)
                        }
                    }
                    // Exact widths: left to itself the grid floats toward the middle.
                    .frame(width: max(0, space.size.width - channelWidth), alignment: .leading)
                }
                .frame(width: space.size.width, alignment: .leading)
            }
        }
        }
    }

    private func timeHeader(from start: Date) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<Int(hours * 2), id: \.self) { step in
                Text(start.addingTimeInterval(Double(step) * 1800).formatted(date: .omitted, time: .shortened))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Marquee.dim)
                    .padding(.leading, 8)
                    .frame(width: 30 * pointsPerMinute, height: 30, alignment: .leading)
            }
        }
    }

    private func row(_ channel: LiveChannel, from start: Date, to end: Date, now: Date) -> some View {
        let shown = (guide.data.programs[channel.id] ?? []).filter { $0.end > start && $0.start < end }
        return ZStack(alignment: .leading) {
            Color.clear.frame(width: x(of: end, from: start), height: rowHeight)
            ForEach(shown) { program in
                let left = max(0, x(of: program.start, from: start))
                let right = min(x(of: end, from: start), x(of: program.end, from: start))
                let onNow = !(now < program.start) && now < program.end
                Button { onPick(channel) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(program.title).font(.headline).foregroundStyle(.white).lineLimit(2)
                        Text(program.detail?.isEmpty == false ? program.detail! : program.start.formatted(date: .omitted, time: .shortened))
                            .font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(width: max(2, right - left - 2), height: rowHeight - 4, alignment: .bottomLeading)
                    .padding(.bottom, 2)
                    .background {
                        // The show's artwork under a dark wash, so a glance shows what's on.
                        ZStack {
                            Marquee.surface
                            // Held to the box's own size: a filled picture otherwise grows past it.
                            Color.clear.overlay { WebPicture(url: program.art) }.clipped()
                            LinearGradient(colors: [.black.opacity(onNow ? 0.5 : 0.65), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .overlay(alignment: .leading) { if onNow { Rectangle().fill(Marquee.gold).frame(width: 3) } }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                // Placed by padding, not offset: an offset moves the picture but leaves the
                // tap area behind, so taps on the tile missed.
                .padding(.leading, left)
                .accessibilityLabel("\(program.title), \(channel.name), \(program.start.formatted(date: .omitted, time: .shortened))")
            }
        }
        .frame(height: rowHeight)
    }

    private func x(of date: Date, from start: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(start) / 60) * pointsPerMinute
    }

    private static func halfHour(before date: Date) -> Date {
        let seconds = date.timeIntervalSince1970
        return Date(timeIntervalSince1970: seconds - seconds.truncatingRemainder(dividingBy: 1800))
    }
}
