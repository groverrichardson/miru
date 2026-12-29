import SwiftUI

/// The chore timer: the egg in the middle of the clock, the chore they're on beside it.
struct ChoreTimerView: View {
    private var clock: ChoreClock { .shared }
    private var sounds: ChoreSounds { .shared }
    @State private var asking = false

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            let roomy = min(proxy.size.width, proxy.size.height) >= 600
            // The clock and the card share the screen, side by side or one above the other.
            let clockSize = wide ? min(proxy.size.width * 0.5, proxy.size.height * 0.92) : min(proxy.size.width * 0.96, proxy.size.height * (roomy ? 0.5 : 0.44))
            ZStack {
                ChoreSky()
                TimelineView(.periodic(from: .now, by: 0.2)) { time in
                    if let run = clock.shown {
                        let now = time.date.timeIntervalSince1970
                        let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                        layout {
                            Group {
                                if let egg = clock.egg, egg.id == run.id {
                                    ChoreHatch(run: egg, size: clockSize * (wide ? 0.9 : 0.82)) {}.id(egg.id)
                                } else {
                                    ChoreRing(run: run, now: now, size: clockSize)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            Group {
                                if run.ended != nil { finished(run, roomy: roomy) } else { card(run, now: now, roomy: roomy) }
                            }
                            .frame(maxWidth: wide ? (roomy ? 440 : 330) : (roomy ? 520 : .infinity))
                            .padding(.horizontal, roomy ? 32 : 16)
                            .padding(.bottom, wide ? 0 : 12)
                            .frame(maxHeight: wide ? .infinity : nil)
                        }
                        .padding(.top, wide ? 0 : roomy ? 50 : 30)
                        // Sideways on a phone the card would reach the music button.
                        .padding(.trailing, wide && !roomy ? 64 : 0)
                    }
                }
                corners
            }
        }
        .accessibilityAddTraits(.isModal)
        .confirmationDialog("Stop the timer?", isPresented: $asking, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { clock.stop() }
            Button("Keep going", role: .cancel) {}
        }
    }

    private var corners: some View {
        VStack {
            HStack {
                corner("chevron.down", "Tuck the timer away") { clock.run == nil ? clock.close() : clock.hide() }
                Spacer()
                corner(sounds.muted ? "speaker.slash.fill" : "music.note", sounds.muted ? "Turn sounds on" : "Turn sounds off") { sounds.setMuted(!sounds.muted) }
            }
            Spacer()
        }
        .padding(16)
    }

    private func corner(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .heavy))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 60, height: 60)
                .background(Circle().fill(.white.opacity(0.16)))
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: The chore they're on

    private func card(_ run: ChoreRun, now: Double, roomy: Bool) -> some View {
        let task = HubStore.shared.plan.tasks[run.step.task]
        let left = run.left(now), title = task?.title ?? "This chore"
        return VStack(spacing: roomy ? 18 : 8) {
            Text(task?.picture ?? "⭐️")
                .font(.system(size: roomy ? 116 : 56))
                .id(run.step.task)
                .transition(.scale.combined(with: .opacity))
                .accessibilityHidden(true)
            Button { Speaker.shared.say(task?.spoken ?? title) } label: {
                HStack(spacing: 12) {
                    Text(title).font(.kid(roomy ? 32 : 22)).multilineTextAlignment(.center).minimumScaleFactor(0.6).lineLimit(2)
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: roomy ? 24 : 18, weight: .heavy)).foregroundStyle(Color.sunshine)
                }
                .foregroundStyle(.white)
                .frame(minHeight: 44)
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel("\(title). Read it out loud")
            HStack(spacing: roomy ? 16 : 10) {
                HoldButton(symbol: "minus", label: "Ten seconds less", size: roomy ? 80 : 60) { clock.press(-10) } onEnd: { clock.letGo() }
                VStack(spacing: 0) {
                    if left > 0 {
                        Text(ChoreTimes.text(left))
                            .font(.kid(roomy ? 60 : 42)).monospacedDigit()
                            .foregroundStyle(.white)
                    } else {
                        // Never a warning: just how much extra it's taking.
                        Text("+" + ChoreTimes.text(-left)).font(.kid(roomy ? 46 : 34)).monospacedDigit().foregroundStyle(Color.skyBlue)
                        Text("Take your time").font(.kid(roomy ? 18 : 15, .bold)).foregroundStyle(.white.opacity(0.8))
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                HoldButton(symbol: "plus", label: "Ten seconds more", size: roomy ? 80 : 60) { clock.press(10) } onEnd: { clock.letGo() }
            }
            Button { withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { clock.didIt() } } label: {
                Label("I did it!", systemImage: "checkmark")
                    .font(.kid(roomy ? 34 : 26)).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, minHeight: roomy ? 84 : 62)
                    .background(Capsule().fill(Color.mint))
            }
            .buttonStyle(BouncyButtonStyle())
            HStack(spacing: 28) {
                if run.steps.count > 1 { small("Skip this one", "forward.fill") { withAnimation { clock.skip() } } }
                small("Stop", "stop.fill") { asking = true }
            }
        }
        .padding(roomy ? 24 : 14)
        .background(RoundedRectangle(cornerRadius: 40, style: .continuous).fill(Color(hex: 0x2A2A62)))
    }

    private func small(_ words: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(words, systemImage: symbol).font(.kid(16, .bold)).foregroundStyle(.white.opacity(0.75)).frame(minHeight: 44)
        }
        .buttonStyle(BouncyButtonStyle())
    }

    private func finished(_ run: ChoreRun, roomy: Bool) -> some View {
        VStack(spacing: roomy ? 26 : 12) {
            HStack(spacing: 10) {
                ForEach(run.steps.filter { $0.took != nil }, id: \.task) { step in
                    Text(HubStore.shared.plan.tasks[step.task]?.picture ?? "⭐️").font(.system(size: roomy ? 44 : 30))
                }
            }
            .accessibilityHidden(true)
            Text("You did it!").font(.kid(roomy ? 42 : 30)).foregroundStyle(.white)
            Button { clock.close() } label: {
                Text(clock.isBedtime ? "Good night!" : "Yay!")
                    .font(.kid(roomy ? 34 : 26)).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, minHeight: roomy ? 84 : 62)
                    .background(Capsule().fill(Color.sunshine))
            }
            .buttonStyle(BouncyButtonStyle())
        }
        .padding(roomy ? 28 : 16)
        .background(RoundedRectangle(cornerRadius: 40, style: .continuous).fill(Color(hex: 0x2A2A62)))
    }
}

/// Stars and soft hills. Nothing bright, for a dark bedroom.
private struct ChoreSky: View {
    var body: some View {
        ZStack {
            SkyBackground()
            Canvas { board, size in
                for n in 0..<60 {
                    // The same sky every time.
                    let x = CGFloat((n * 7919) % 1000) / 1000 * size.width, y = CGFloat((n * 6271) % 1000) / 1000 * size.height * 0.75
                    let r = 1 + CGFloat(n % 4) * 0.5
                    board.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.25 + Double(n % 5) * 0.1)))
                }
                for (color, high, low) in [(Color(hex: 0x242470), 0.8, 0.9), (Color(hex: 0x1C1C58), 0.88, 0.96)] {
                    var hill = Path()
                    hill.move(to: CGPoint(x: 0, y: size.height * low))
                    hill.addQuadCurve(to: CGPoint(x: size.width * 0.55, y: size.height * (high + 0.05)), control: CGPoint(x: size.width * 0.28, y: size.height * (high - 0.05)))
                    hill.addQuadCurve(to: CGPoint(x: size.width, y: size.height * high), control: CGPoint(x: size.width * 0.8, y: size.height * (low + 0.03)))
                    hill.addLine(to: CGPoint(x: size.width, y: size.height))
                    hill.addLine(to: CGPoint(x: 0, y: size.height))
                    board.fill(hill, with: .color(color))
                }
            }
            .ignoresSafeArea()
        }
        .accessibilityHidden(true)
    }
}

/// The big clock: a ring with a piece for each chore, as long as its time.
private struct ChoreRing: View {
    let run: ChoreRun
    let now: Double
    let size: CGFloat

    static let colors: [Color] = [.skyBlue, .bubblegum, .mint, .sunshine, .grape, .coral]

    private struct Piece { var index: Int; var from: Double; var to: Double; var color: Color }

    /// Where each piece starts and ends, in turns around the ring. A very short chore still gets a piece they can see.
    private var pieces: [Piece] {
        let open = run.steps.indices.filter { !run.steps[$0].skipped }
        let all = open.reduce(0) { $0 + run.steps[$1].seconds }
        let sizes = open.map { max(run.steps[$0].seconds, all * 0.055) }, whole = max(1, sizes.reduce(0, +))
        var at = 0.0
        return zip(open, sizes).map { index, seconds in
            defer { at += seconds / whole }
            return Piece(index: index, from: at, to: at + seconds / whole, color: Self.colors[index % Self.colors.count])
        }
    }

    var body: some View {
        let many = run.steps.count > 1, line = size * 0.072, radius = size * (many ? 0.35 : 0.41)
        let pieces = pieces, gap = pieces.count > 1 ? 0.018 : 0
        ZStack {
            ForEach(pieces, id: \.index) { piece in
                let from = piece.from + gap, to = max(from + 0.001, piece.to - gap)
                Circle().trim(from: from, to: to)
                    .stroke(piece.color.opacity(0.22), style: StrokeStyle(lineWidth: line, lineCap: .round))
                let lit = run.lit(piece.index, now)
                if lit > 0 {
                    // It empties the way a clock turns.
                    Circle().trim(from: to - (to - from) * lit, to: to)
                        .stroke(piece.color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                }
            }
            .rotationEffect(.degrees(-90))
            .frame(width: radius * 2, height: radius * 2)
            if many {
                ForEach(pieces, id: \.index) { piece in badge(piece, away: radius + line * 1.4) }
            }
            VStack(spacing: 0) {
                ChoreEgg(progress: progress, size: size * (many ? 0.42 : 0.6))
                if many {
                    Text(ChoreTimes.text(run.totalLeft(now)))
                        .font(.kid(size * 0.1)).monospacedDigit().foregroundStyle(.white)
                        .accessibilityLabel("\(ChoreTimes.text(run.totalLeft(now))) left for everything")
                }
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.3), value: run.at)
    }

    /// The egg cracks along with the whole list, not each chore.
    private var progress: Double {
        let whole = run.steps.filter { !$0.skipped }.reduce(0) { $0 + $1.seconds }
        return whole <= 0 ? 1 : min(1, max(0, 1 - run.totalLeft(now) / whole))
    }

    private func badge(_ piece: Piece, away: CGFloat) -> some View {
        let turn = (piece.from + piece.to) / 2 * 2 * .pi, step = run.steps[piece.index], current = piece.index == run.at
        return Text(HubStore.shared.plan.tasks[step.task]?.picture ?? "⭐️")
            .font(.system(size: size * (current ? 0.082 : 0.062)))
            .overlay(alignment: .bottomTrailing) {
                if step.took != nil {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: size * 0.036, weight: .heavy)).foregroundStyle(Color.ink, Color.mint).offset(x: 4, y: 2)
                }
            }
            .offset(x: sin(turn) * away, y: -cos(turn) * away)
            .accessibilityHidden(true)
    }
}

/// Plus or minus: one step a tap, and quicker the longer it's held.
private struct HoldButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    let onStep: () -> Void
    let onEnd: () -> Void
    @State private var holding: Task<Void, Never>?

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .black))
            .foregroundStyle(Color.ink)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.sunshine))
            .scaleEffect(holding == nil ? 1 : 0.92)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in begin() }.onEnded { _ in end() })
            .onDisappear { end() }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                onStep()
                onEnd()
            }
    }

    private func begin() {
        guard holding == nil else { return }
        onStep()
        holding = Task {
            var wait = 0.45
            while true {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                onStep()
                wait = max(0.06, wait == 0.45 ? 0.22 : wait * 0.9)
            }
        }
    }

    private func end() {
        guard let running = holding else { return }
        running.cancel()
        holding = nil
        onEnd()
    }
}

/// The way back to a timer that's tucked away.
struct ChoreChip: View {
    @Environment(\.kidMetrics) private var metrics
    private var clock: ChoreClock { .shared }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { time in
            if let run = clock.run {
                Button { clock.show() } label: {
                    HStack(spacing: 8) {
                        Text(HubStore.shared.plan.tasks[run.step.task]?.picture ?? "🥚")
                        Text(ChoreTimes.text(max(0, run.left(time.date.timeIntervalSince1970)))).monospacedDigit()
                    }
                    .font(.kid(22)).foregroundStyle(Color.ink)
                    .padding(.horizontal, 18).frame(minHeight: 54)
                    .background(Capsule().fill(Color.sunshine))
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                }
                .buttonStyle(BouncyButtonStyle())
                .accessibilityLabel("Back to the timer")
            }
        }
        .padding(.top, metrics.roomy ? 126 : 84)
        .padding(.trailing, 18)
    }
}

/// Starts one clock for a whole list, or goes back to it.
struct ChoreListButton: View {
    @Environment(\.kidMetrics) private var metrics
    let section: HubPlan.Section
    let kid: String
    let moment: HubMoment
    private var clock: ChoreClock { .shared }

    var body: some View {
        let plan = HubStore.shared.plan, steps = plan.steps(section.tasks, kid: kid, day: moment.day)
        let on = clock.run?.list == section.list.id
        if plan.isTogether(section.list), !steps.isEmpty {
            Button { on ? clock.show() : clock.start(section.tasks, list: section.list.id) } label: {
                HStack(spacing: 14) {
                    Image(systemName: on ? "hourglass" : "play.fill").font(.system(size: metrics.roomy ? 28 : 22, weight: .heavy))
                    Text(on ? "Back to the timer" : "Start \(section.list.name.lowercased())").font(.kid(metrics.roomy ? 26 : 20)).lineLimit(1).minimumScaleFactor(0.6)
                    Spacer(minLength: 6)
                    if !on { Text("\(Int((steps.reduce(0) { $0 + $1.seconds } / 60).rounded(.up))) min").font(.kid(metrics.roomy ? 20 : 16, .bold)).opacity(0.75) }
                }
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: metrics.roomy ? 72 : 58)
                .background(Capsule().fill(Color.mint))
            }
            .buttonStyle(BouncyButtonStyle())
        }
    }
}

/// "I'm doing this one": starts the chore's own timer.
struct ChoreStartButton: View {
    @Environment(\.kidMetrics) private var metrics
    let task: HubTask
    let seconds: Double
    private var clock: ChoreClock { .shared }

    var body: some View {
        let mine = clock.run?.step.task == task.id, size: CGFloat = metrics.roomy ? 50 : 44
        // Bedtime is one clock, so another chore never throws it away. It goes back to bedtime.
        Button { mine || clock.run?.list != nil ? clock.show() : clock.start([task], list: nil) } label: {
            Image(systemName: mine ? "hourglass" : "timer")
                .font(.system(size: metrics.roomy ? 22 : 18, weight: .heavy))
                .foregroundStyle(Color.ink)
                .frame(width: size, height: size)
                .background(Circle().fill(mine ? Color.skyBlue : Color.mint))
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(mine ? "Back to the timer" : "Start the timer for \(task.title), \(ChoreTimes.text(seconds))")
    }
}
