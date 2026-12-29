import SwiftUI

/// A kid's day: every list in order, big pictures, tap to check off.
struct TodayView: View {
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
    private var store: HubStore { .shared }
    @State private var adding = false
    @State private var showReminders = false
    @State private var cheer = false

    private var kid: String { session.user.uuid }
    private var name: String { session.user.title }

    var body: some View {
        // The clock moves the "now" list along by itself.
        TimelineView(.periodic(from: .now, by: 20)) { _ in
            let moment = store.moment
            let plan = store.plan
            let sections = plan.sections(for: kid, moment)
            let current = Self.current(sections, plan: plan, kid: kid, moment: moment)
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        header(plan, moment)
                        if sections.isEmpty {
                            VStack(spacing: 14) {
                                Text("🎉").font(.system(size: 80))
                                Text("Nothing to do today!").font(.kid(28)).foregroundStyle(.white)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 50)
                        }
                        ForEach(sections) { section in
                            HubSectionView(section: section, kid: kid, moment: moment, isCurrent: section.id == current) { celebrate() }
                                .id(section.id)
                        }
                        extras(plan)
                    }
                    .padding(.top, 10)
                    .padding(.bottom, 130)
                }
                // The first list is already in view, under the greeting and the allowance bar.
                .onAppear { if let current, current != sections.first?.id { scroller.scrollTo(current, anchor: .top) } }
                .onChange(of: current) { _, next in
                    if let next { withAnimation { scroller.scrollTo(next, anchor: .top) } }
                }
            }
        }
        .overlay { if cheer { HubCheer().allowsHitTesting(false) } }
        .refreshable { await HubCloud.shared.sync() }
        .task { await HubCloud.shared.keepUp() }
        .sheet(isPresented: $adding) { KidAddView(kid: kid) }
        .sheet(isPresented: $showReminders) { KidRemindersView(kid: kid) }
    }

    /// The list to work on: the latest one that has started and isn't finished, or else the next one.
    static func current(_ sections: [HubPlan.Section], plan: HubPlan, kid: String, moment: HubMoment) -> String? {
        let open = sections.filter { !plan.allChecked($0.tasks, kid: kid, day: moment.day) }
        let started = open.filter { ($0.start ?? 0) <= moment.minutes }
        return (started.max { ($0.start ?? 0) < ($1.start ?? 0) } ?? open.first)?.id
    }

    private func header(_ plan: HubPlan, _ moment: HubMoment) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(greeting(moment) + ", \(name)!")
                    .font(.kid(metrics.roomy ? 38 : 28))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 8)
                Text(HubTime.text(moment.minutes))
                    .font(.kid(metrics.roomy ? 26 : 20))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.7))
            }
            if moment.practice {
                Label("Practice school day. Nothing here counts.", systemImage: "theatermasks.fill")
                    .font(.kid(17, .bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(Color.sunshine))
            } else if let excuse = plan.excuse(kid, day: moment.day) {
                Label(excuse == .sick ? "Rest day. Feel better!" : excuse == .travel ? "Trip day. Have fun!" : "No school today!", systemImage: excuse.symbol)
                    .font(.kid(19, .bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(Color.skyBlue))
            }
            AllowanceBar(week: plan.week(for: kid, start: HubDay.weekStart(store.today)))
        }
        .padding(.horizontal, metrics.sidePadding)
    }

    private func greeting(_ moment: HubMoment) -> String {
        switch moment.minutes {
        case ..<720: return "Good morning"
        case ..<1020: return "Good afternoon"
        default: return "Good evening"
        }
    }

    @ViewBuilder
    private func extras(_ plan: HubPlan) -> some View {
        let canAdd = plan.canAddTasks(kid, day: store.today), canRemind = plan.canSetReminders(kid, day: store.today)
        if canAdd || canRemind {
            HStack(spacing: 14) {
                if canAdd { bigButton("Add my own", "plus.circle.fill", .mint) { adding = true } }
                if canRemind { bigButton("My reminders", "alarm.fill", .grape) { showReminders = true } }
            }
            .padding(.horizontal, metrics.sidePadding)
        }
        let waiting = plan.askedFor().filter { $0.addedBy == kid }
        if !waiting.isEmpty {
            Label("Waiting for a grown-up to say yes: " + waiting.map(\.title).joined(separator: ", "), systemImage: "hourglass")
                .font(.kid(16, .bold))
                .foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, metrics.sidePadding)
        }
    }

    private func bigButton(_ label: String, _ symbol: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .font(.kid(metrics.roomy ? 22 : 17))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(Capsule().fill(color))
        }
        .buttonStyle(BouncyButtonStyle())
    }

    private func celebrate() {
        cheer = true
        Speaker.shared.say("You did it! Great job!")
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            cheer = false
        }
    }
}

/// The week's allowance: approved tasks fill it, ones waiting for a grown-up show lighter.
struct AllowanceBar: View {
    @Environment(\.kidMetrics) private var metrics
    let week: HubPlan.Week

    var body: some View {
        if week.assigned > 0 {
            let color: Color = week.earned ? .mint : .sunshine
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Allowance").font(.kid(metrics.roomy ? 20 : 17))
                    Spacer()
                    if week.earned { Text("You earned it!").font(.kid(metrics.roomy ? 20 : 17)).foregroundStyle(Color.mint) }
                    Text("\(week.percent)%").font(.kid(metrics.roomy ? 22 : 18)).monospacedDigit()
                }
                .foregroundStyle(.white)
                GeometryReader { proxy in
                    let w = proxy.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.16))
                        Capsule().fill(color.opacity(0.4)).frame(width: w * min(1, week.fraction + week.waitingFraction))
                        Capsule().fill(color).frame(width: w * min(1, week.fraction))
                        // Where the week is earned.
                        RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 4).offset(x: w * CGFloat(week.passPercent) / 100 - 2)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 24)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.panel))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Allowance, \(week.percent) percent. \(week.earned ? "You earned it" : "\(week.passPercent) percent earns it")")
        }
    }
}

private struct HubSectionView: View {
    @Environment(\.kidMetrics) private var metrics
    private var store: HubStore { .shared }
    let section: HubPlan.Section
    let kid: String
    let moment: HubMoment
    let isCurrent: Bool
    let onFinished: () -> Void

    var body: some View {
        let done = section.tasks.filter { store.plan.state($0, kid: kid, day: moment.day).isChecked }.count
        let finished = done == section.tasks.count
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(section.list.picture).font(.system(size: metrics.headerSize * 1.3))
                VStack(alignment: .leading, spacing: 0) {
                    Text(section.list.name).font(.kid(metrics.headerSize)).foregroundStyle(.white)
                    if let start = section.start {
                        Text(HubTime.text(start)).font(.kid(metrics.roomy ? 17 : 14, .bold)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                Spacer()
                Text(finished ? "All done!" : "\(done) of \(section.tasks.count)")
                    .font(.kid(metrics.roomy ? 20 : 16))
                    .foregroundStyle(finished ? Color.mint : .white.opacity(0.75))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ChoreListButton(section: section, kid: kid, moment: moment)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.roomy ? 420 : 280), spacing: 14)], spacing: 14) {
                ForEach(section.tasks) { task in
                    HubTaskCard(task: task, state: store.plan.state(task, kid: kid, day: moment.day),
                                timer: store.plan.isTogether(section.list) ? nil : store.plan.seconds(for: task)) { toggle(task) }
                }
            }
        }
        .padding(metrics.roomy ? 18 : 12)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(isCurrent ? Color.skyBlue.opacity(0.2) : Color.panel)
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Color.skyBlue, lineWidth: isCurrent ? 4 : 0))
        )
        .opacity(finished && !isCurrent ? 0.7 : 1)
        .padding(.horizontal, metrics.sidePadding)
    }

    private func toggle(_ task: HubTask) {
        let state = store.plan.state(task, kid: kid, day: moment.day)
        // A parent already said yes: it stays done.
        if state == .finished, HubPlan.needsReview(task) { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { store.setDone(task, kid: kid, !state.isChecked) }
        if !state.isChecked, store.plan.allChecked(section.tasks, kid: kid, day: moment.day) { onFinished() }
    }
}

/// One task: a big picture, the words, a speaker and a check circle. The whole card checks it off.
private struct HubTaskCard: View {
    @Environment(\.kidMetrics) private var metrics
    let task: HubTask
    let state: HubPlan.State
    /// How long its own timer runs. nil = no timer button.
    var timer: Double? = nil
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: metrics.roomy ? 14 : 9) {
            Button(action: onTap) {
                HStack(spacing: metrics.roomy ? 14 : 10) {
                    Text(task.picture)
                        .font(.system(size: metrics.roomy ? 50 : 36))
                        .fixedSize()
                        .frame(width: metrics.roomy ? 74 : 52, height: metrics.roomy ? 74 : 52)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.16)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.title)
                            .font(.kid(metrics.roomy ? 21 : 17))
                            .foregroundStyle(.white)
                            .strikethrough(state.isChecked, color: .white.opacity(0.6))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if let note { Text(note).font(.kid(14, .bold)).foregroundStyle(noteColor).lineLimit(2).multilineTextAlignment(.leading) }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: mark)
                        .font(.system(size: metrics.roomy ? 42 : 34, weight: .bold))
                        .foregroundStyle(markColor)
                        .contentTransition(.symbolEffect(.replace))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(task.title)
            .accessibilityValue(state.isChecked ? "Done" : note ?? "Not done")
            .accessibilityAddTraits(.isButton)
            if let timer, !state.isChecked, task.approval == .approved { ChoreStartButton(task: task, seconds: timer) }
            Button { Speaker.shared.say(task.spoken) } label: {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: metrics.roomy ? 20 : 17, weight: .heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: metrics.roomy ? 50 : 44, height: metrics.roomy ? 50 : 44)
                    .background(Circle().fill(Color.sunshine))
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel("Read \(task.title) out loud")
        }
        .padding(metrics.roomy ? 12 : 9)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(state.isChecked ? Color.mint.opacity(0.22) : .white.opacity(0.08)))
    }

    private var mark: String {
        switch state {
        case .todo: return "circle"
        case .waiting, .finished: return "checkmark.circle.fill"
        case .redo: return "arrow.counterclockwise.circle.fill"
        }
    }

    private var markColor: Color {
        switch state {
        case .todo: return .white.opacity(0.5)
        case .waiting: return .sunshine
        case .finished: return .mint
        case .redo: return .coral
        }
    }

    private var noteColor: Color {
        if case .redo = state { return .coral }
        return .white.opacity(0.65)
    }

    private var note: String? {
        switch state {
        case .redo(let words): return words.flatMap { $0.isEmpty ? nil : "Try again: \($0)" } ?? "Try this one again"
        case .waiting: return "A grown-up will check it"
        default:
            var parts: [String] = []
            if let project = task.project { parts.append(project) }
            if let due = task.due { parts.append("Due " + HubWords.day(due)) }
            if let minutes = task.minutes { parts.append("About \(minutes) min") }
            if task.bonus { parts.append("Bonus") }
            if let alarm = task.alarm { parts.append(HubTime.text(alarm)) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }
}

enum HubWords {
    /// "today", "tomorrow", "Friday" or "Jan 12".
    static func day(_ key: String) -> String {
        let today = HubDay.key(Date())
        if key == today { return "today" }
        if key == HubDay.adding(1, to: today) { return "tomorrow" }
        guard let date = HubDay.date(key) else { return key }
        if key > today, key < HubDay.adding(7, to: today) { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func money(_ cents: Int) -> String { (Decimal(cents) / 100).formatted(.currency(code: "USD")) }

    static func days(_ days: [Int]) -> String {
        switch Set(days) {
        case Set(1...7): return "Every day"
        case Set(2...6): return "Weekdays"
        case [1, 7]: return "Weekends"
        case Set(1...6): return "Every day but Saturday"
        default:
            let names = Calendar.current.shortWeekdaySymbols
            return days.sorted().compactMap { (1...7).contains($0) ? names[$0 - 1] : nil }.joined(separator: ", ")
        }
    }
}

/// Stars falling when a list is finished.
private struct HubCheer: View {
    @State private var fall = false

    var body: some View {
        GeometryReader { proxy in
            ForEach(0..<26, id: \.self) { index in
                Text(["⭐️", "🎉", "💛", "✨"][index % 4])
                    .font(.system(size: CGFloat(26 + (index * 7) % 30)))
                    .position(x: proxy.size.width * CGFloat((index * 37) % 100) / 100, y: fall ? proxy.size.height + 60 : -60)
                    .animation(.easeIn(duration: 1.5 + Double(index % 5) * 0.2).delay(Double(index % 7) * 0.07), value: fall)
            }
        }
        .accessibilityHidden(true)
        .onAppear { fall = true }
    }
}

/// Shown in place of shows and movies while Miru is locked.
struct HubLockedView: View {
    @Environment(\.kidMetrics) private var metrics
    let lock: HubPlan.Lock
    var onListen: () -> Void = {}
    let onToday: () -> Void
    @Environment(Session.self) private var session
    @State private var showGate = false
    @State private var giving = false

    private var isTime: Bool { lock.isTime }
    private static var said: HubPlan.Lock?

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: isTime ? "moon.stars.fill" : "lock.fill")
                .font(.system(size: metrics.roomy ? 110 : 80)).foregroundStyle(Color.sunshine).accessibilityHidden(true)
            Text(lock.title).font(.kid(metrics.roomy ? 38 : 28)).foregroundStyle(.white).multilineTextAlignment(.center)
            Text(lock.detail).font(.kid(metrics.roomy ? 22 : 18, .bold)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
            HStack(spacing: 14) {
                if isTime {
                    Button(action: onListen) {
                        PictureLabel(symbol: "headphones", color: .skyBlue, size: 76, wide: true)
                    }
                    .buttonStyle(BouncyButtonStyle())
                    .accessibilityLabel("Listen")
                    askButton
                } else {
                    Button(action: onToday) {
                        PictureLabel(symbol: "checklist", color: .bubblegum, size: 76, wide: true)
                    }
                    .buttonStyle(BouncyButtonStyle())
                    .accessibilityLabel("Go to my list")
                }
                Button { Speaker.shared.say(lock.title + " " + lock.detail) } label: {
                    IconBubble(symbol: "speaker.wave.2.fill", color: .skyBlue, size: 76)
                }
                .buttonStyle(BouncyButtonStyle())
                .accessibilityLabel("Read this out loud")
            }
            if isTime {
                Button("Grown-ups") { showGate = true }
                    .font(.kid(17, .bold)).foregroundStyle(.white.opacity(0.7)).frame(minWidth: 140, minHeight: 50)
            }
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Said out loud once, for a kid who can't read it yet.
        .onAppear {
            guard Self.said != lock else { return }
            Self.said = lock
            Speaker.shared.say(lock.title)
        }
        // For when a parent's phone isn't around: the hub passcode opens it right here.
        .sheet(isPresented: $showGate) { ParentGateView { giving = true } }
        .confirmationDialog("More time for \(session.user.title)", isPresented: $giving, titleVisibility: .visible) {
            Button("15 minutes") { give(15) }
            Button("30 minutes") { give(30) }
            Button("The rest of the day") { give(ClockRules.More.restOfDay) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func give(_ minutes: Int) { HubStore.shared.giveTime(minutes, kid: session.user.uuid) }

    @ViewBuilder
    private var askButton: some View {
        let store = HubStore.shared, kid = session.user.uuid
        // Without the family's devices connected nobody would hear it.
        if HubCloud.shared.joined {
            if store.plan.isAskingForTime(kid, store.today) {
                Text("You asked! A grown-up will answer.").font(.kid(20, .bold)).foregroundStyle(Color.mint)
            } else if store.plan.saidNotNow(kid, store.today) {
                Text("Not right now.").font(.kid(20, .bold)).foregroundStyle(.white.opacity(0.8))
            } else {
                Button { store.askForTime(kid: kid) } label: {
                    PictureLabel(symbol: "hand.raised.fill", color: .mint, size: 76)
                }
                .buttonStyle(BouncyButtonStyle())
                .accessibilityLabel("Ask for more time")
            }
        }
    }
}
