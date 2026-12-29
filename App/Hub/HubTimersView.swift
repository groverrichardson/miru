import SwiftUI

/// Chore timers for parents: start one on a kid's iPad, see how it's going, and set how long each chore gets.
struct HubTimersView: View {
    private var store: HubStore { .shared }

    var body: some View {
        List {
            ForEach(store.kids) { kid in KidTimerSection(kid: kid) }
            Section {
                ForEach(store.plan.sortedLists().filter { !tasks($0).isEmpty }) { list in
                    NavigationLink { HubTimesView(listID: list.id) } label: {
                        HStack(spacing: 12) {
                            Text(list.picture).font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(list.name)
                                Text(detail(list)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("How long each chore gets")
            } footer: {
                Text("Timers never count as screen time, and they work after it's used up.")
            }
        }
        .navigationTitle("Chore timers")
        .hubList()
        .refreshable { await HubCloud.shared.sync() }
    }

    private func tasks(_ list: HubList) -> [HubTask] { store.plan.tasks.values.filter { $0.listID == list.id && !$0.once } }

    private func detail(_ list: HubList) -> String {
        let all = tasks(list).compactMap { store.plan.seconds(for: $0) }
        guard !all.isEmpty else { return "No timers" }
        let whole = ChoreTimes.text(all.reduce(0, +))
        return store.plan.isTogether(list) ? "One clock, \(whole)" : "\(all.count) timer" + (all.count == 1 ? "" : "s")
    }
}

private struct KidTimerSection: View {
    private var store: HubStore { .shared }
    let kid: HubKid
    @State private var busy = false

    var body: some View {
        let moment = store.moment
        Section {
            TimelineView(.periodic(from: .now, by: 0.5)) { time in
                let now = time.date.timeIntervalSince1970
                if let run = store.plan.isOn(kid.id, now) { going(run, now) } else { starts(moment) }
            }
        } header: {
            Text(kid.name)
        }
    }

    private func going(_ run: ChoreRun, _ now: Double) -> some View {
        let task = store.plan.tasks[run.step.task], left = run.left(now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(task?.picture ?? "⭐️").font(.largeTitle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task?.title ?? "A chore").font(.headline)
                    if run.list != nil {
                        Text("\(ChoreTimes.text(run.totalLeft(now))) left for everything").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(left > 0 ? ChoreTimes.text(left) : "+" + ChoreTimes.text(-left))
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(left > 0 ? Color.primary : Color.skyBlue)
            }
            HStack {
                Button("−1 min") { change { $0.add(-60, now: Date().timeIntervalSince1970) } }
                Button("+1 min") { change { $0.add(60, now: Date().timeIntervalSince1970) } }
                Spacer()
                Button("Stop", role: .destructive) { change { $0.stop(now: Date().timeIntervalSince1970) } }
            }
            .buttonStyle(.bordered)
            .disabled(busy)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func starts(_ moment: HubMoment) -> some View {
        let sections = store.plan.sections(for: kid.id, moment)
        let together = sections.filter { store.plan.isTogether($0.list) && !store.plan.steps($0.tasks, kid: kid.id, day: moment.day).isEmpty }
        let ones = sections.filter { !store.plan.isTogether($0.list) }.flatMap(\.tasks).filter { !store.plan.steps([$0], kid: kid.id, day: moment.day).isEmpty }
        VStack(alignment: .leading, spacing: 14) {
            ForEach(together) { section in
                Button { store.startTimer(section.tasks, list: section.list.id, kid: kid.id, fromParent: true) } label: {
                    Label("Start \(section.list.name.lowercased())", systemImage: "play.fill")
                }
            }
            if !ones.isEmpty {
                Menu {
                    ForEach(ones) { task in
                        Button(task.picture + " " + task.title) { store.startTimer([task], list: nil, kid: kid.id, fromParent: true) }
                    }
                } label: { Label("Start a chore", systemImage: "timer") }
            }
            if together.isEmpty, ones.isEmpty { Text("Everything is done for today.").foregroundStyle(.secondary) }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }

    /// Gets the newest first, so a kid who just moved on isn't sent back.
    private func change(_ edit: @escaping (inout ChoreRun) -> Void) {
        busy = true
        Task {
            await HubCloud.shared.sync()
            if var run = store.plan.isOn(kid.id, Date().timeIntervalSince1970) {
                edit(&run)
                store.setRun(run)
            }
            busy = false
        }
    }
}

/// The time each chore on a list gets.
private struct HubTimesView: View {
    private var store: HubStore { .shared }
    let listID: String

    var body: some View {
        if let list = store.plan.lists[listID] {
            List {
                Section {
                    Toggle("One clock for the whole list", isOn: Binding(get: { store.plan.isTogether(list) }, set: { store.setTogether($0, for: list) }))
                } footer: {
                    Text("One start button and one big clock. Time left over goes to the last chore. Off means each chore starts its own timer.")
                }
                Section {
                    ForEach(store.plan.tasks.values.filter { $0.listID == listID && !$0.once }.sorted { ($0.order, $0.title) < ($1.order, $1.title) }) { ChoreTimeRow(task: $0) }
                }
            }
            .navigationTitle(list.picture + " " + list.name)
            .hubList()
        }
    }
}

/// One chore's time: a switch, and half a minute more or less.
private struct ChoreTimeRow: View {
    private var store: HubStore { .shared }
    let task: HubTask

    var body: some View {
        let seconds = store.plan.seconds(for: task)
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { seconds != nil }, set: { store.setTime($0 ? usual : 0, for: task) })) {
                Label { Text(task.title) } icon: { Text(task.picture) }
            }
            if let seconds {
                Stepper(value: Binding(get: { Int(seconds) }, set: { store.setTime($0, for: task) }), in: 30...ChoreTimes.longest, step: 30) {
                    Text(ChoreTimes.text(seconds)).font(.title3.weight(.semibold).monospacedDigit())
                }
                .accessibilityLabel("Time for \(task.title)")
            }
        }
        .padding(.vertical, 2)
    }

    private var usual: Int {
        let own = ChoreTimes.usual[task.id] ?? 0
        return own > 0 ? own : ChoreTimes.otherwise
    }
}
