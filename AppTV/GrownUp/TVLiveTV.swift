import SwiftUI

/// The Live TV tab: every channel as a big picture card (On Now), or the time grid (Guide).
struct TVLiveTVView: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var guide
    @Environment(MarqueeNav.self) private var nav
    @State private var mode = Mode.now
    @State private var picturesReady = false

    enum Mode: String, CaseIterable, Identifiable {
        case now = "On Now", guide = "Guide"
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if guide.data.isEmpty {
                if guide.loaded {
                    VStack(spacing: 24) {
                        Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: 80)).foregroundStyle(Marquee.gold)
                        Text("Live TV isn't answering").font(.title2.weight(.bold)).foregroundStyle(.white)
                        Text("The guide comes from the Live TV computer. Make sure it's awake.").font(.headline).foregroundStyle(Marquee.dim)
                        Button("Try Again") { Task { await guide.load(session: session) } }
                    }
                } else {
                    MiruLoading()
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 30) {
                        ForEach(Mode.allCases) { option in
                            Button { mode = option } label: { Text(option.rawValue).fontWeight(mode == option ? .bold : .regular) }
                                .overlay(alignment: .bottom) {
                                    if mode == option { Capsule().fill(Marquee.gold).frame(height: 4).offset(y: 14) }
                                }
                        }
                        if guide.usingSavedCopy {
                            Label("Saved guide. The Live TV computer isn't answering.", systemImage: "clock.arrow.circlepath")
                                .font(.callout).foregroundStyle(Marquee.gold)
                        }
                    }
                    .padding(.horizontal, TVG.side)
                    .padding(.top, 20)
                    .focusSection()
                    switch mode {
                    case .now: TVOnNowGrid { nav.watching = $0 }
                    case .guide: TVGuideGrid { nav.watching = $0 }
                    }
                }
            }
        }
        .tvLoadingCover(ready: picturesReady, style: .grownUp)
        .task {
            if !guide.loaded || guide.isStale { await guide.load(session: session) }
            // The guide can be in before the titles are, and the pictures come from the titles.
            await guide.loadTitles(session: session)
            let now = Date()
            let first = guide.data.channels.prefix(9)
            await TVPrefetch.wait(first.map { guide.picture(guide.data.program(on: $0.id, at: now), .card, session: session) } + first.map(\.logo))
            picturesReady = true
            // The rest of what's on now, quietly, for scrolling.
            await PictureCache.shared.prefetch(guide.data.channels.compactMap { guide.picture(guide.data.program(on: $0.id, at: now), .card, session: session) }, limit: .seconds(20))
        }
    }
}

/// Every channel as a card: the show's artwork, the channel, what's on, how far along, and what's next.
struct TVOnNowGrid: View {
    @Environment(LiveGuide.self) private var guide
    let onPick: (LiveChannel) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(560), spacing: 40), count: 3), spacing: 46) {
                    ForEach(guide.data.channels) { channel in
                        Button { onPick(channel) } label: {
                            TVChannelCard(channel: channel,
                                          now: guide.data.program(on: channel.id, at: context.date),
                                          next: guide.data.next(on: channel.id, after: context.date),
                                          date: context.date)
                        }
                        .buttonStyle(TVGFocus(corner: 20))
                    }
                }
                .padding(.horizontal, TVG.side)
                .padding(.vertical, 34)
            }
        }
    }
}

struct TVChannelCard: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var guide
    let channel: LiveChannel
    let now: LiveProgram?
    let next: LiveProgram?
    let date: Date
    private let width: CGFloat = 560

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            WebPicture(url: guide.picture(now, .card, session: session))
                .frame(width: width, height: width * 0.56)
                // Dark enough that the words in front win, light enough to still see the show.
                .overlay(LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    WebPicture(url: channel.logo, contentMode: .fit).frame(width: 80, height: 44)
                    Text("\(channel.number)  \(channel.name)").font(.callout.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let now {
                    Text(now.title).font(.title3.weight(.heavy)).foregroundStyle(.white).lineLimit(2)
                    if let detail = now.detail, !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }
                    ThinProgress(progress: now.progress(at: date))
                }
                if let next {
                    Text("Next \(next.start.formatted(date: .omitted, time: .shortened))  \(next.title)")
                        .font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
            }
            .padding(20)
        }
        .frame(width: width, height: width * 0.56)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Channel \(channel.number), \(channel.name). Now: \(now?.title ?? "nothing listed")")
    }
}

/// The time grid: a row per channel, shows laid out across the next few hours.
struct TVGuideGrid: View {
    @Environment(LiveGuide.self) private var guide
    let onPick: (LiveChannel) -> Void
    private let pointsPerMinute: CGFloat = 9
    private let rowHeight: CGFloat = 110
    private let hours: Double = 4

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let start = Self.halfHour(before: context.date)
            let end = start.addingTimeInterval(hours * 3600)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: 260)
                        ForEach(0..<Int(hours * 2), id: \.self) { slot in
                            Text(start.addingTimeInterval(Double(slot) * 1800).formatted(date: .omitted, time: .shortened))
                                .font(.caption.weight(.semibold)).foregroundStyle(Marquee.faint)
                                .frame(width: 30 * pointsPerMinute, alignment: .leading)
                        }
                    }
                    ForEach(guide.data.channels) { channel in
                        GuideRow(channel: channel, programs: programs(on: channel, from: start, to: end), start: start, end: end,
                                 now: context.date, pointsPerMinute: pointsPerMinute, rowHeight: rowHeight) { onPick(channel) }
                    }
                }
                .padding(.horizontal, TVG.side)
                .padding(.vertical, 30)
            }
        }
    }

    private func programs(on channel: LiveChannel, from: Date, to: Date) -> [LiveProgram] {
        (guide.data.programs[channel.id] ?? []).filter { $0.end > from && $0.start < to }
    }

    static func halfHour(before date: Date) -> Date {
        let seconds = date.timeIntervalSince1970
        return Date(timeIntervalSince1970: seconds - seconds.truncatingRemainder(dividingBy: 1800))
    }
}

/// One channel's row in the guide.
private struct GuideRow: View {
    let channel: LiveChannel
    let programs: [LiveProgram]
    let start: Date
    let end: Date
    let now: Date
    let pointsPerMinute: CGFloat
    let rowHeight: CGFloat
    let onPick: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                WebPicture(url: channel.logo, contentMode: .fit).frame(width: 90, height: 50)
                Text(String(channel.number)).font(.caption.weight(.bold)).foregroundStyle(Marquee.dim)
            }
            .frame(width: 260, alignment: .leading)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(programs) { program in block(program) }
                }
            }
            .scrollClipDisabled()
        }
    }

    private func block(_ program: LiveProgram) -> some View {
        let shownStart = max(program.start, start)
        let minutes = CGFloat(min(program.end, end).timeIntervalSince(shownStart) / 60)
        let width = max(60, minutes * pointsPerMinute - 6)
        let onNow = !(now < program.start) && now < program.end
        return Button(action: onPick) {
            VStack(alignment: .leading, spacing: 4) {
                Text(program.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(program.start.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(Marquee.faint)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(width: width, height: rowHeight, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(onNow ? Marquee.raised : Marquee.surface))
        }
        .buttonStyle(TVGFocus(corner: 10))
    }
}
