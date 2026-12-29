import SwiftUI
import UserNotifications

/// Everything about the kids' schedule, behind its own passcode. Opens from a grown-up's phone, or
/// from a kid's iPad through their profile picture.
struct ParentHubView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    /// The grown-up check was just passed on the way here, so picking the first passcode doesn't ask again.
    var proved = false
    @State private var unlocked = HubGate.isFresh || Sample.isOn
    @State private var firstTry: String?

    var body: some View {
        Group {
            if unlocked {
                NavigationStack {
                    HubHome()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                }
                .arrivalNote()
                .tint(Marquee.gold)
            } else if let hash = HubStore.shared.plan.settings.passcodeHash {
                PasscodeView(title: "Kids' Hub", subtitle: "Type the hub passcode", check: { HubFamily.passcodeHash($0) == hash }, onPass: { _ in open() }, closesOnPass: false)
            } else if !GrownUpCheck.isFresh, firstTry == nil, !provedGrownUp, !proved {
                // No passcode yet: prove you're a grown-up before picking one.
                ParentGateView(onPass: { provedGrownUp = true }, closesOnPass: false)
            } else {
                PasscodeView(
                    title: firstTry == nil ? "Pick a hub passcode" : "Type it once more",
                    subtitle: firstTry == nil ? "Four digits only parents know. It works on every family device." : nil,
                    check: { firstTry == nil || $0 == firstTry },
                    onPass: { code in
                        guard firstTry != nil else { return firstTry = code }
                        HubStore.shared.updateSettings { $0.passcodeHash = HubFamily.passcodeHash(code) }
                        open()
                    },
                    closesOnPass: false,
                    countsGuesses: false
                )
                .id(firstTry ?? "first")
            }
        }
        .preferredColorScheme(.dark)
        .task { await HubCloud.shared.keepUp() }
        .onAppear { HubStore.shared.setKids(from: model) }
    }

    @State private var provedGrownUp = false

    private func open() {
        HubGate.passed()
        unlocked = true
    }
}

/// Remembers a passed hub passcode for a few minutes.
@MainActor
enum HubGate {
    private static var last: Date?
    static var isFresh: Bool { last.map { Date().timeIntervalSince($0) < 180 } ?? false }
    static func passed() { last = Date() }
    static func forget() { last = nil }
}

extension HubStore {
    func setKids(from model: AppModel) {
        setKids(model.kids.map { HubKid(id: $0.uuid, name: $0.title) })
    }

    /// How many things wait for a parent, for the badge.
    var waitingCount: Int { reviewCount + askingForTime.count }
    var reviewCount: Int { plan.reviewQueue().count + plan.askedFor().count }
    var askingForTime: [HubKid] { kids.filter { plan.isAskingForTime($0.id, today) } }
}

private struct HubHome: View {
    private var store: HubStore { .shared }
    private var cloud: HubCloud { .shared }

    var body: some View {
        let plan = store.plan
        List {
            if cloud.family == nil, !hidesDevices {
                Section {
                    NavigationLink { HubDevicesView() } label: {
                        row("Connect your family's devices", "iphone.and.arrow.forward", detail: "So you can approve from your phone")
                    }
                }
            }
            Section {
                NavigationLink { HubReviewView() } label: {
                    row("To review", "checkmark.circle", detail: store.reviewCount == 0 ? "All caught up" : "\(store.reviewCount) waiting")
                }
                .badge(store.reviewCount)
                NavigationLink { HubTimeView() } label: { row("Screen time", "hourglass", detail: timeDetail) }
                    .badge(store.askingForTime.count)
                NavigationLink { HubTimersView() } label: { row("Chore timers", "timer", detail: timerDetail) }
            }
            Section("This week") {
                ForEach(store.kids) { kid in
                    NavigationLink { HubAllowanceView(kid: kid) } label: { WeekRow(kid: kid, week: plan.week(for: kid.id, start: HubDay.weekStart(store.today))) }
                }
            }
            Section {
                NavigationLink { HubScheduleView() } label: { row("Schedule", "calendar", detail: "Lists, tasks, days and times") }
                NavigationLink { HubDaysOffView() } label: { row("Days off", "airplane", detail: "Sick, travel and no school") }
                if cloud.kid == nil {
                    NavigationLink { HubKindnessView() } label: { row("Kindness log", "heart", detail: "Only parents see this") }
                }
            }
            Section {
                NavigationLink { HubLockView() } label: { row("School mornings", "lock", detail: lockDetail) }
                NavigationLink { HubKidsView() } label: { row("What each kid can do", "figure.2.and.child.holdinghands", detail: "Allowance, own tasks, reminders") }
                if !hidesDevices { NavigationLink { HubDevicesView() } label: { row("Devices and passcode", "ipad.and.iphone", detail: HubStatusText.text(cloud)) } }
            }
        }
        .navigationTitle("Kids' Hub")
        .hubList()
        .refreshable { await cloud.sync() }
    }

    /// There are no other devices to connect in a made-up family.
    private var hidesDevices: Bool {
        Sample.isOn
    }

    private var timeDetail: String {
        let asking = store.askingForTime
        if !asking.isEmpty { return asking.map(\.name).formatted(.list(type: .and)) + (asking.count == 1 ? " wants" : " want") + " more time" }
        return store.plan.settings.clockOn ? "Daily limit on the kids' iPads" : "Off"
    }

    private var timerDetail: String {
        let on = store.kids.filter { store.plan.isOn($0.id, Date().timeIntervalSince1970) != nil }
        return on.isEmpty ? "Start bedtime, or change how long chores get" : on.map(\.name).formatted(.list(type: .and)) + (on.count == 1 ? " has" : " have") + " one going"
    }

    private var lockDetail: String {
        let s = store.plan.settings
        if s.practiceNow { return "On now, for practice" }
        return s.schoolStarts > store.today ? "Start " + HubWords.day(s.schoolStarts) : (s.lockOn ? "Lock on" : "Lock off") + ", " + (s.alarmsOn ? "alarms on" : "alarms off")
    }

    private func row(_ title: String, _ symbol: String, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: symbol).foregroundStyle(Marquee.gold) }
    }
}

extension View {
    func hubList() -> some View {
        listStyle(.insetGrouped).scrollContentBackground(.hidden).marqueeBackground()
    }
}

enum HubStatusText {
    @MainActor static func text(_ cloud: HubCloud) -> String {
        guard cloud.family != nil else { return "This device only" }
        guard Edition.hasICloud else { return "On this home's Wi-Fi" }
        switch cloud.status {
        case .off, .working: return "Checking…"
        case .upToDate: return "Up to date"
        case .needsAccount: return "Sign in to iCloud on this device"
        case .failed(let why): return "Can't reach iCloud: \(why)"
        }
    }
}

private struct WeekRow: View {
    let kid: HubKid
    let week: HubPlan.Week

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(kid.name).font(.headline)
                Spacer()
                Text("\(week.percent)%").font(.headline.monospacedDigit()).foregroundStyle(week.earned ? Color.mint : .primary)
            }
            ProgressView(value: min(1, week.fraction)).tint(week.earned ? Color.mint : Marquee.gold)
            Text("\(week.approved) of \(week.assigned) approved" + (week.waiting > 0 ? ", \(week.waiting) waiting" : "")).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Review

private struct HubReviewView: View {
    private var store: HubStore { .shared }
    @State private var sendingBack: HubPlan.ReviewItem?
    @State private var note = ""

    var body: some View {
        let queue = store.plan.reviewQueue(), asked = store.plan.askedFor()
        List {
            if queue.isEmpty, asked.isEmpty {
                ContentUnavailableView("All caught up", systemImage: "checkmark.circle", description: Text("Finished chores and homework show up here."))
                    .listRowBackground(Color.clear)
            }
            if !asked.isEmpty {
                Section("Wants to add") { ForEach(asked) { AskedRow(task: $0) } }
            }
            ForEach(store.kids) { kid in
                let mine = queue.filter { $0.kid == kid.id }
                if !mine.isEmpty {
                    Section {
                        ForEach(mine) { item in
                            HStack(spacing: 12) {
                                Text(item.task.picture).font(.title)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.task.title)
                                    Text(HubWords.day(item.day).capitalized + " · " + (store.plan.lists[item.task.listID]?.name ?? "") + (item.task.bonus ? " · Bonus" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button { note = ""; sendingBack = item } label: { Image(systemName: "arrow.uturn.backward.circle.fill").font(.title).foregroundStyle(Color.coral) }
                                    .buttonStyle(.borderless).accessibilityLabel("Send \(item.task.title) back")
                                Button { withAnimation { store.review(item, .approved) } } label: { Image(systemName: "checkmark.circle.fill").font(.title).foregroundStyle(Color.mint) }
                                    .buttonStyle(.borderless).accessibilityLabel("Approve \(item.task.title)")
                            }
                        }
                    } header: {
                        HStack {
                            Text(kid.name)
                            Spacer()
                            Button("Approve all \(mine.count)") { withAnimation { mine.forEach { store.review($0, .approved) } } }.font(.subheadline.weight(.semibold)).textCase(nil)
                        }
                    }
                }
            }
        }
        .navigationTitle("To review")
        .hubList()
        .refreshable { await HubCloud.shared.sync() }
        .alert("Send it back?", isPresented: Binding(get: { sendingBack != nil }, set: { if !$0 { sendingBack = nil } })) {
            TextField("What needs fixing? (optional)", text: $note)
            Button("Send back") {
                if let item = sendingBack { store.review(item, .redo, note: note.isEmpty ? nil : note) }
                sendingBack = nil
            }
            Button("Cancel", role: .cancel) { sendingBack = nil }
        } message: {
            Text("It goes back on \(sendingBack.map { store.name(of: $0.kid) + "'s" } ?? "their") list to do again.")
        }
    }
}

private struct AskedRow: View {
    private var store: HubStore { .shared }
    let task: HubTask

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(task.picture).font(.title)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("No") { answer { $0.approval = .declined } }.tint(Color.coral)
                Spacer()
                if !task.bonus { Button("Yes, earns allowance") { answer { $0.approval = .approved; $0.earns = true } }.tint(Marquee.gold) }
                Button("Yes") { answer { $0.approval = .approved } }.tint(Color.mint)
            }
            .buttonStyle(.bordered)
            .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 4)
    }

    private var detail: String {
        var parts = [task.addedBy.map { store.name(of: $0) } ?? ""]
        if let project = task.project { parts.append("Project: " + project) } else { parts.append(task.bonus ? "Extra chore" : "Homework") }
        if let due = task.due { parts.append("Due " + HubWords.day(due)) }
        if let minutes = task.minutes { parts.append("\(minutes) min") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func answer(_ change: (inout HubTask) -> Void) {
        var changed = task
        change(&changed)
        withAnimation { store.setTask(changed) }
    }
}

// MARK: - Allowance

private struct HubAllowanceView: View {
    private var store: HubStore { .shared }
    let kid: HubKid

    var body: some View {
        let thisWeek = HubDay.weekStart(store.today)
        let weeks = (0..<9).map { store.plan.week(for: kid.id, start: HubDay.adding(-7 * $0, to: thisWeek)) }
        List {
            Section("This week") {
                WeekRow(kid: kid, week: weeks[0])
                LabeledContent("Needs", value: "\(weeks[0].passPercent)% approved")
                if weeks[0].extras > 0 { LabeledContent("Extra chores", value: "\(weeks[0].extras), " + HubWords.money(weeks[0].bonusCents)) }
                LabeledContent("Payday", value: "Sunday, " + (HubDay.date(HubDay.adding(7, to: thisWeek))?.formatted(.dateTime.month(.abbreviated).day()) ?? ""))
            }
            Section {
                ForEach(weeks.dropFirst().filter { store.plan.firstDay != nil && ($0.assigned > 0 || $0.extras > 0) }, id: \.start) { week in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(span(week.start))
                            Text("\(week.percent)%" + (week.extras > 0 ? " + \(week.extras) extra" : "") + (week.waiting > 0 ? ", \(week.waiting) still to review" : ""))
                                .font(.caption).foregroundStyle(week.earned ? Color.mint : .secondary)
                        }
                        Spacer()
                        if let paid = week.paid {
                            Button("Paid \(HubWords.money(paid.cents))", systemImage: "checkmark") { store.setPaid(nil, kid: kid.id, week: week.start) }.tint(Color.mint)
                        } else if week.totalCents > 0 {
                            Button("Pay \(HubWords.money(week.totalCents))") { store.setPaid(week.totalCents, kid: kid.id, week: week.start) }.tint(Marquee.gold)
                        } else {
                            Text("No allowance").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.bordered)
                }
            } header: {
                Text("Past weeks")
            } footer: {
                Text("Pay marks a week as paid. Miru doesn't move any money. Tap Paid to undo it.")
            }
        }
        .navigationTitle(kid.name)
        .hubList()
    }

    private func span(_ start: String) -> String {
        guard let a = HubDay.date(start), let b = HubDay.date(HubDay.adding(6, to: start)) else { return start }
        return a.formatted(.dateTime.month(.abbreviated).day()) + " to " + b.formatted(.dateTime.month(.abbreviated).day())
    }
}

// MARK: - Schedule

private struct HubScheduleView: View {
    private var store: HubStore { .shared }
    @State private var editing: HubList?

    var body: some View {
        List {
            Section {
                ForEach(store.plan.sortedLists()) { list in
                    NavigationLink { HubListView(listID: list.id) } label: {
                        HStack(spacing: 12) {
                            Text(list.picture).font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(list.name)
                                Text(detail(list)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onMove { from, to in
                    var all = store.plan.sortedLists()
                    all.move(fromOffsets: from, toOffset: to)
                    for (index, list) in all.enumerated() where list.order != index {
                        var moved = list
                        moved.order = index
                        store.setList(moved)
                    }
                }
            } footer: {
                Text("Tap a list to change its tasks, days, times and who it's for.")
            }
            Button("New list", systemImage: "plus") {
                editing = HubList(id: UUID().uuidString, name: "", picture: "⭐️", kids: store.kids.map(\.id), days: HubDefaults.everyDay, order: store.plan.lists.count)
            }
        }
        .navigationTitle("Schedule")
        .toolbar { EditButton() }
        .hubList()
        .sheet(item: $editing) { ListEditor(list: $0, isNew: true) }
    }

    private func detail(_ list: HubList) -> String {
        var parts = [HubWords.days(list.days)]
        if list.schoolOnly { parts = ["School days"] }
        if let start = list.start { parts.append(HubTime.text(start)) }
        if list.kids.count < store.kids.count { parts.append(list.kids.map { store.name(of: $0) }.joined(separator: ", ")) }
        if list.alarmText != nil { parts.append("Alarm") }
        return parts.joined(separator: " · ")
    }
}

private struct HubListView: View {
    @Environment(\.dismiss) private var dismiss
    private var store: HubStore { .shared }
    let listID: String
    @State private var editingList: HubList?
    @State private var editing: HubTask?
    @State private var asking = false

    private var tasks: [HubTask] {
        store.plan.tasks.values.filter { $0.listID == listID && !$0.once && $0.approval == .approved }.sorted { ($0.order, $0.title) < ($1.order, $1.title) }
    }

    private var onces: [HubTask] {
        store.plan.tasks.values.filter { $0.listID == listID && $0.once && $0.approval == .approved }.sorted { ($0.due ?? $0.from ?? "") > ($1.due ?? $1.from ?? "") }
    }

    var body: some View {
        if let list = store.plan.lists[listID] {
            List {
                Section {
                    Button { editingList = list } label: {
                        LabeledContent("Name, days and time") { Text(HubWords.days(list.days)).foregroundStyle(.secondary) }
                    }
                }
                Section {
                    ForEach(tasks) { task in row(task) }
                        .onMove { from, to in
                            var all = tasks
                            all.move(fromOffsets: from, toOffset: to)
                            for (index, task) in all.enumerated() where task.order != index {
                                var moved = task
                                moved.order = index
                                store.setTask(moved)
                            }
                        }
                        .onDelete { offsets in
                            let all = tasks
                            offsets.forEach { store.removeTask(all[$0]) }
                        }
                    Button("Add a task", systemImage: "plus") {
                        editing = HubTask(id: UUID().uuidString, listID: listID, title: "", picture: "⭐️",
                                          earns: [.homework, .nightly, .weekend].contains(list.kind), order: tasks.count)
                    }
                } header: { Text("Tasks") }
                if !onces.isEmpty {
                    Section("One time") {
                        ForEach(onces) { row($0) }
                            .onDelete { offsets in
                                let all = onces
                                offsets.forEach { store.removeTask(all[$0]) }
                            }
                    }
                }
                Section { Button("Delete this list", role: .destructive) { asking = true } }
            }
            .navigationTitle(list.picture + " " + list.name)
            .toolbar { EditButton() }
            .hubList()
            .sheet(item: $editingList) { ListEditor(list: $0, isNew: false) }
            .sheet(item: $editing) { TaskEditor(task: $0) }
            .confirmationDialog("Delete \(list.name) and its tasks?", isPresented: $asking, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    store.removeList(list)
                    dismiss()
                }
            }
        }
    }

    private func row(_ task: HubTask) -> some View {
        Button { editing = task } label: {
            HStack(spacing: 12) {
                Text(task.picture).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title).foregroundStyle(.white)
                    let line = detail(task)
                    if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func detail(_ task: HubTask) -> String {
        var parts: [String] = []
        if let due = task.due { parts.append("Due " + HubWords.day(due)) }
        if let days = task.days { parts.append(HubWords.days(days)) }
        if let kids = task.kids { parts.append(kids.map { store.name(of: $0) }.joined(separator: ", ")) }
        if let alarm = task.alarm { parts.append("Alarm " + HubTime.text(alarm)) }
        if task.earns { parts.append("Earns allowance") }
        return parts.joined(separator: " · ")
    }
}

private struct KidPicker: View {
    @Binding var kids: [String]

    var body: some View {
        ForEach(HubStore.shared.kids) { kid in
            Toggle(kid.name, isOn: Binding(
                get: { kids.contains(kid.id) },
                set: { on in kids = on ? kids + [kid.id] : kids.filter { $0 != kid.id } }
            ))
        }
    }
}

private struct ListEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var list: HubList
    let isNew: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name", text: $list.name) }
                Section("Who") { KidPicker(kids: $list.kids) }
                Section("Days") {
                    DayPicker(days: $list.days)
                    Toggle("Only on school days", isOn: $list.schoolOnly)
                }
                Section {
                    Toggle("Starts at a set time", isOn: Binding(get: { list.start != nil }, set: { on in
                        list.start = on ? 8 * 60 : nil
                        if !on { list.startByDay = nil }
                    }))
                    if let start = list.start {
                        TimeRow(label: "Time", minutes: Binding(get: { start }, set: { list.start = $0 }))
                        ForEach(list.days, id: \.self) { day in
                            let own = list.startByDay?[String(day)]
                            HStack {
                                Toggle(Calendar.current.weekdaySymbols[day - 1] + " is different", isOn: Binding(get: { own != nil }, set: { on in
                                    var times = list.startByDay ?? [:]
                                    times[String(day)] = on ? start : nil
                                    list.startByDay = times.isEmpty ? nil : times
                                }))
                            }
                            if let own { TimeRow(label: "   Time", minutes: Binding(get: { own }, set: { list.startByDay?[String(day)] = $0 })) }
                        }
                    }
                }
                if list.start != nil {
                    Section {
                        Toggle("Voice alarm when it starts", isOn: Binding(get: { list.alarmText != nil }, set: { list.alarmText = $0 ? "Time for \(list.name.lowercased())!" : nil }))
                        if let text = list.alarmText { SaysField(text: Binding(get: { text }, set: { list.alarmText = $0 })) }
                    }
                }
                Section("Picture") { PicturePicker(picture: $list.picture) }
            }
            .navigationTitle(isNew ? "New list" : "Edit list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        HubStore.shared.setList(list)
                        dismiss()
                    }
                    .disabled(list.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// The words an alarm says, with a button to hear them.
private struct SaysField: View {
    @Binding var text: String

    var body: some View {
        HStack {
            TextField("What it says", text: $text, axis: .vertical)
            Button { Speaker.shared.say(text) } label: { Image(systemName: "speaker.wave.2.fill") }.buttonStyle(.borderless).accessibilityLabel("Hear it")
        }
    }
}

private struct TaskEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var task: HubTask

    var body: some View {
        let list = HubStore.shared.plan.lists[task.listID]
        NavigationStack {
            Form {
                Section { TextField("Brush my teeth", text: $task.title) }
                Section {
                    Toggle("Earns allowance", isOn: $task.earns).disabled(task.bonus)
                } footer: {
                    Text("These wait for a parent to approve them, and count toward the week.")
                }
                Section("Who") {
                    KidPicker(kids: Binding(get: { task.kids ?? list?.kids ?? [] }, set: { kids in
                        task.kids = Set(kids) == Set(list?.kids ?? []) ? nil : kids
                    }))
                }
                if !task.once {
                    Section("Days") {
                        DayPicker(days: Binding(get: { task.days ?? list?.days ?? [] }, set: { days in
                            task.days = Set(days) == Set(list?.days ?? []) ? nil : days
                        }))
                    }
                }
                Section {
                    Toggle("Voice alarm", isOn: Binding(get: { task.alarm != nil }, set: { task.alarm = $0 ? (list?.start ?? 16 * 60) : nil }))
                    if let alarm = task.alarm {
                        TimeRow(label: "Time", minutes: Binding(get: { alarm }, set: { task.alarm = $0 }))
                        SaysField(text: Binding(get: { task.alarmText ?? task.title }, set: { task.alarmText = $0 }))
                    }
                } footer: {
                    Text("It goes off whether or not the task is already checked.")
                }
                Section("Picture") { PicturePicker(picture: $task.picture) }
            }
            .navigationTitle("Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        HubStore.shared.setTask(task)
                        dismiss()
                    }
                    .disabled(task.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Days off

private struct HubDaysOffView: View {
    private var store: HubStore { .shared }
    @State private var reason: HubExcuse.Reason = .sick
    @State private var kids: Set<String> = []
    @State private var from = Date()
    @State private var to = Date()

    var body: some View {
        List {
            Section {
                Picker("What kind?", selection: $reason) { ForEach(HubExcuse.Reason.allCases) { Text($0.label).tag($0) } }
                Picker("Who?", selection: $kids) {
                    Text("Everyone").tag(Set<String>())
                    ForEach(store.kids) { Text($0.name).tag(Set([$0.id])) }
                }
                DatePicker("First day", selection: $from, displayedComponents: .date)
                DatePicker("Last day", selection: $to, in: from..., displayedComponents: .date)
                Button("Mark \(count == 1 ? "this day" : "these \(count) days")") { mark() }.font(.headline)
            } footer: {
                Text("Sick and travel days drop out of the allowance math. No school days keep chores, but rest the school lists. All of them turn off the lock and alarms.")
            }
            let marked = store.plan.excuses.compactMap { key, value -> MarkedDay? in
                let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
                return parts.count == 2 ? MarkedDay(day: parts[0], kid: parts[1], reason: value.reason) : nil
            }
            .filter { $0.day >= HubDay.adding(-14, to: store.today) }
            .sorted { ($0.day, $0.kid) < ($1.day, $1.kid) }
            if !marked.isEmpty {
                Section("Marked") {
                    ForEach(marked) { item in
                        Label {
                            LabeledContent(store.name(of: item.kid) + ", " + item.reason.label.lowercased(), value: HubWords.day(item.day))
                        } icon: { Image(systemName: item.reason.symbol).foregroundStyle(Marquee.gold) }
                    }
                    .onDelete { offsets in offsets.forEach { store.setExcuse(nil, kid: marked[$0].kid, day: marked[$0].day) } }
                }
            }
        }
        .navigationTitle("Days off")
        .toolbar { EditButton() }
        .hubList()
        .onChange(of: from) { if to < from { to = from } }
    }

    private var count: Int { days.count }

    private var days: [String] {
        let last = HubDay.key(max(from, to))
        var day = HubDay.key(from), all: [String] = []
        // A year at most, so a slip on the date wheel can't fill the calendar.
        while day <= last, all.count < 366 {
            all.append(day)
            day = HubDay.adding(1, to: day)
        }
        return all
    }

    private func mark() {
        for kid in kids.isEmpty ? store.kids.map(\.id) : Array(kids) {
            for day in days { store.setExcuse(reason, kid: kid, day: day) }
        }
    }
}

private struct MarkedDay: Identifiable {
    var day: String
    var kid: String
    var reason: HubExcuse.Reason
    var id: String { day + "/" + kid }
}

// MARK: - Kindness

private struct HubKindnessView: View {
    private var store: HubStore { .shared }
    @State private var editing: HubKindness?

    var body: some View {
        let notes = store.plan.kindness.values.sorted { ($0.day, $0.id) > ($1.day, $1.id) }
        List {
            Section {
                Button("Write down a kind moment", systemImage: "plus") {
                    editing = HubKindness(id: UUID().uuidString, kid: store.kids.first?.id ?? "", day: store.today, text: "")
                }
                Toggle("Sunday reminder to share them", isOn: Binding(
                    get: { store.plan.settings.kindnessNudge },
                    set: { on in
                        store.updateSettings { $0.kindnessNudge = on }
                        Task { await HubNudge.plan() }
                    }))
            } footer: {
                Text("Just for parents. The kids never see this, and it has nothing to do with allowance.")
            }
            ForEach(Dictionary(grouping: notes) { HubDay.weekStart($0.day) }.sorted { $0.key > $1.key }, id: \.key) { week, notes in
                Section("Week of " + HubWords.day(week)) {
                    ForEach(notes) { note in
                        Button { editing = note } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(note.text).foregroundStyle(.white)
                                Text(store.name(of: note.kid) + " · " + HubWords.day(note.day)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in offsets.forEach { store.removeKindness(notes[$0]) } }
                }
            }
        }
        .navigationTitle("Kindness log")
        .hubList()
        .sheet(item: $editing) { KindnessEditor(note: $0) }
    }
}

private struct KindnessEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var note: HubKindness

    var body: some View {
        NavigationStack {
            Form {
                Picker("Who?", selection: $note.kid) { ForEach(HubStore.shared.kids) { Text($0.name).tag($0.id) } }.pickerStyle(.segmented)
                TextField("Shared the last cookie", text: $note.text, axis: .vertical).lineLimit(3...8)
                DatePicker("When", selection: Binding(get: { HubDay.date(note.day) ?? Date() }, set: { note.day = HubDay.key($0) }), in: ...Date(), displayedComponents: .date)
            }
            .navigationTitle("Kind moment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        HubStore.shared.setKindness(note)
                        dismiss()
                        Task { await HubNudge.plan() }
                    }
                    .disabled(note.text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// The optional Sunday evening note on a parent's phone: "3 kind moments for Mia this week".
@MainActor
enum HubNudge {
    static func plan() async {
        let center = UNUserNotificationCenter.current(), store = HubStore.shared
        center.removePendingNotificationRequests(withIdentifiers: ["hub-kindness"])
        guard store.plan.settings.kindnessNudge, HubCloud.shared.kid == nil else { return }
        // The week that ends this coming Sunday: Monday through Sunday.
        let calendar = Calendar.current
        guard let fire = calendar.nextDate(after: Date(), matching: DateComponents(hour: 18, weekday: 1), matchingPolicy: .nextTime) else { return }
        let last = HubDay.key(fire), first = HubDay.adding(-6, to: last)
        let counts = store.kids.compactMap { kid -> String? in
            let n = store.plan.kindness.values.filter { $0.kid == kid.id && $0.day >= first && $0.day <= last }.count
            return n == 0 ? nil : "\(n) kind moment\(n == 1 ? "" : "s") for \(kid.name)"
        }
        guard !counts.isEmpty, (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "Worth sharing"
        content.body = counts.joined(separator: " and ") + " this week."
        content.sound = .default
        try? await center.add(UNNotificationRequest(
            identifier: "hub-kindness", content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire), repeats: false)))
    }
}

// MARK: - School mornings

private struct HubLockView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    private var store: HubStore { .shared }
    private var alarms: HubAlarms { .shared }
    @State private var testing: String?

    private func setting<T>(_ path: WritableKeyPath<HubSettings, T>) -> Binding<T> {
        Binding(get: { store.plan.settings[keyPath: path] }, set: { value in store.updateSettings { $0[keyPath: path] = value } })
    }

    var body: some View {
        let s = store.plan.settings
        List {
            Section {
                DatePicker("School starts", selection: Binding(get: { HubDay.date(s.schoolStarts) ?? Date() }, set: { day in store.updateSettings { $0.schoolStarts = HubDay.key(day) } }), displayedComponents: .date)
                Toggle("Practice now", isOn: setting(\.practiceNow))
            } header: { Text("When") } footer: {
                Text("Until school starts, weekdays count as break: no morning lists, lock or school alarms. Practice now treats every weekday as a school day on all your devices, so you can try real mornings over break. Turn it off when you're done.")
            }
            Section {
                Toggle("Lock Miru on school mornings", isOn: setting(\.lockOn))
                if s.lockOn {
                    TimeRow(label: "Locked from", minutes: setting(\.lockFrom))
                    TimeRow(label: "Opens again at", minutes: setting(\.leaveAt))
                    Toggle("Finishing Get ready opens Miru early", isOn: setting(\.stage2Unlocks))
                    Toggle("Lock the TVs too", isOn: setting(\.lockCoversTV))
                    Toggle("Lock Listen too", isOn: setting(\.lockCoversListen))
                }
            } header: { Text("The lock") } footer: {
                Text("Finishing the Morning list opens Miru. It locks again when Get ready starts, and opens at the time above. Change when Get ready starts in Schedule.")
            }
            Section {
                Toggle("Learning time", isOn: Binding(get: { store.learningAllowed }, set: { on in store.updateSettings { $0.setLearning(on, today: HubDay.key(Date())) } }))
                ForEach(store.kids) { kid in
                    let rules = app.rules.rules(for: kid.id)
                    LabeledContent(kid.name, value: LearningStatus(name: kid.name, own: rules.learningOn(isKid: true), settings: s, ends: rules.learningEnds).words)
                }
            } header: { Text("Learning time") } footer: {
                Text("Only educational titles on weekday mornings. This switch is for the whole family. Each kid also has one in Parent Settings, with the time it ends. Turned off before school starts, it comes back by itself that day.")
            }
            Section {
                Toggle("Voice alarms", isOn: setting(\.alarmsOn))
                LabeledContent("Set on this device", value: HubCloud.shared.kid == nil ? "None, it isn't a kid's iPad" : "\(alarms.scheduledCount) in the next week")
                if alarms.permission != .authorized, HubCloud.shared.kid != nil {
                    Button("Allow alarms on this iPad") { Task { await alarms.askPermission() } }
                }
                if let problem = alarms.problem { Text("Some alarms couldn't be set: \(problem)").font(.caption).foregroundStyle(Color.coral) }
            } header: { Text("Alarms") } footer: {
                Text("They ring on each kid's own iPad, even when Miru is closed or a Focus is on.")
            }
            Section {
                Button("Ring an alarm in 10 seconds", systemImage: "alarm") {
                    Task { testing = await alarms.test(in: 10) ?? "It rings in 10 seconds. Lock the iPad, open a game, or turn it sideways to try it for real." }
                }
                if let until = s.testLockUntil, until > Date().timeIntervalSince1970 {
                    Button("Unlock Miru everywhere", systemImage: "lock.open") { store.updateSettings { $0.testLockUntil = nil } }
                } else {
                    Button("Lock Miru everywhere for 5 minutes", systemImage: "lock") { store.updateSettings { $0.testLockUntil = Date().timeIntervalSince1970 + 300 } }
                }
            } header: { Text("Try it") }
            Section {
                if store.practiceOffset != nil {
                    Button("Stop pretending", systemImage: "stop.circle") { store.endPractice() }
                } else {
                    ForEach(HubDefaults.pretendTimes, id: \.minutes) { pretend($0.words, $0.minutes) }
                }
            } header: { Text("Pretend it's a school day at") } footer: {
                Text("Only on this device, and nothing checked off counts. Pick a time, then open a kid's profile. It ends when you stop it or close Miru.")
            }
        }
        .navigationTitle("School mornings")
        .hubList()
        .alert("Alarm test", isPresented: Binding(get: { testing != nil }, set: { if !$0 { testing = nil } })) { Button("OK") {} } message: { Text(testing ?? "") }
    }

    private func pretend(_ label: String, _ minutes: Int) -> some View {
        Button(label) { store.startPractice(at: minutes) }
    }
}

// MARK: - Kids

private struct HubKidsView: View {
    private var store: HubStore { .shared }

    var body: some View {
        List {
            ForEach(store.kids) { kid in
                let mine = store.plan.kidSettings[kid.id] ?? HubKidSettings()
                Section(kid.name) {
                    Stepper("Allowance " + HubWords.money(mine.allowanceCents), value: number(kid, \.allowanceCents), in: 0...10_000, step: 50)
                    Stepper("Each extra chore " + HubWords.money(mine.bonusCents), value: number(kid, \.bonusCents), in: 0...5_000, step: 25)
                    starts("Can add their own tasks", kid, \.addsTasksFrom)
                    if mine.addsTasksFrom != nil {
                        Toggle("A parent says yes first", isOn: Binding(get: { mine.addsNeedApproval }, set: { on in store.updateKid(kid.id) { $0.addsNeedApproval = on } }))
                    }
                    starts("Can set their own reminders", kid, \.remindersFrom)
                }
            }
            Section {
                Stepper("Needs \(store.plan.settings.passPercent)% of the week", value: Binding(get: { store.plan.settings.passPercent }, set: { value in store.updateSettings { $0.passPercent = value } }), in: 50...100, step: 5)
            } header: { Text("Everyone") } footer: {
                Text("Below that, there's no allowance that week. Extra chores still pay.")
            }
        }
        .navigationTitle("What each kid can do")
        .hubList()
    }

    private func number(_ kid: HubKid, _ path: WritableKeyPath<HubKidSettings, Int>) -> Binding<Int> {
        Binding(get: { (store.plan.kidSettings[kid.id] ?? HubKidSettings())[keyPath: path] }, set: { value in store.updateKid(kid.id) { $0[keyPath: path] = value } })
    }

    @ViewBuilder
    private func starts(_ label: String, _ kid: HubKid, _ path: WritableKeyPath<HubKidSettings, String?>) -> some View {
        let day = (store.plan.kidSettings[kid.id] ?? HubKidSettings())[keyPath: path]
        Toggle(label, isOn: Binding(get: { day != nil }, set: { on in store.updateKid(kid.id) { $0[keyPath: path] = on ? store.today : nil } }))
        if let day, day > store.today {
            DatePicker("Starting", selection: Binding(get: { HubDay.date(day) ?? Date() }, set: { date in store.updateKid(kid.id) { $0[keyPath: path] = HubDay.key(date) } }), displayedComponents: .date)
        }
    }
}

// MARK: - Devices

struct HubDevicesView: View {
    private var store: HubStore { .shared }
    private var cloud: HubCloud { .shared }
    @State private var typed = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var showCode = false
    @State private var asking = false
    @State private var newPasscode = false
    @State private var firstTry: String?

    var body: some View {
        List {
            if let family = cloud.family {
                Section {
                    LabeledContent("Status", value: HubStatusText.text(cloud))
                    if showCode {
                        VStack(spacing: 14) {
                            Text(HubFamily.pretty(family.code)).font(.title2.monospaced().weight(.bold)).textSelection(.enabled)
                            if let image = Self.qr("\(Edition.scheme)://family?code=\(family.code)") {
                                Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(width: 200, height: 200)
                                    .padding(10).background(RoundedRectangle(cornerRadius: 12).fill(.white))
                                    .accessibilityLabel("A code to scan with the other device's camera")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Button("Show the family code") { showCode = true }
                    }
                } header: { Text("Your family") } footer: {
                    Text("On each other iPad and phone, open \(Edition.name)'s Kids' Hub and type this code, or point its Camera app at the square. Treat it like a password.")
                }
            } else {
                Section {
                    Button("Start a new family") { run { await cloud.createFamily(); showCode = true } }
                } footer: { Text("Do this once, on one parent's phone. The other devices join it.") }
                Section {
                    TextField("ABCD-EFGH-JKMN", text: $typed).textInputAutocapitalization(.characters).autocorrectionDisabled().font(.title3.monospaced())
                    Button("Join") { join(typed) }.disabled(HubFamily.clean(typed).count != HubFamily.length)
                } header: { Text("Join with a code") }
            }
            if busy { HStack { ProgressView(); Text("One moment…").foregroundStyle(.secondary) } }
            Section {
                Picker("This device is", selection: Binding(get: { cloud.role.tag }, set: { tag in
                    if tag.hasPrefix("kid:") {
                        cloud.setRole(.kid(String(tag.dropFirst(4))))
                        Task { await HubAlarms.shared.askPermission() }
                    } else {
                        cloud.setRole(tag == "parent" ? .parent : .shared)
                        Task {
                            if tag == "parent" { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) }
                            await HubAlarms.shared.schedule()
                        }
                    }
                })) {
                    Text("A parent's").tag("parent")
                    ForEach(store.kids) { Text("\($0.name)'s").tag("kid:" + $0.id) }
                    Text("Shared").tag("shared")
                }
            } footer: {
                Text("Parents' phones get told when something needs a look. A kid's own iPad rings that kid's alarms.")
            }
            Section {
                Button("Change the hub passcode") { firstTry = nil; newPasscode = true }
                if cloud.family != nil { Button("Disconnect this device", role: .destructive) { asking = true } }
            }
        }
        .navigationTitle("Devices and passcode")
        .hubList()
        .alert("That didn't work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
        .confirmationDialog("Disconnect this device?", isPresented: $asking, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { cloud.leave(); showCode = false }
        } message: { Text("What's here stays here, but it stops sharing with your other devices.") }
        .sheet(isPresented: $newPasscode) {
            PasscodeView(title: firstTry == nil ? "New hub passcode" : "Type it once more", check: { firstTry == nil || $0 == firstTry }, onPass: { code in
                guard firstTry != nil else { return firstTry = code }
                store.updateSettings { $0.passcodeHash = HubFamily.passcodeHash(code) }
                newPasscode = false
            }, closesOnPass: false, countsGuesses: false)
            .id(firstTry ?? "first")
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task {
            await work()
            busy = false
        }
    }

    private func join(_ code: String) {
        run {
            do {
                if try await !cloud.join(code) { problem = "No family has that code. Check it on the other device and try again." }
            } catch {
                problem = "Miru couldn't reach iCloud. \(error.localizedDescription)"
            }
        }
    }

    private static func qr(_ text: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        guard let image = filter.outputImage, let made = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: made)
    }
}

extension HubRole {
    var tag: String {
        switch self {
        case .parent: return "parent"
        case .shared: return "shared"
        case .kid(let id): return "kid:" + id
        }
    }
}

/// Opened by scanning the square on a parent's phone: joins, then asks whose device this is.
struct HubJoinView: View {
    @Environment(\.dismiss) private var dismiss
    let code: String
    @State private var stage: Stage = .joining

    private enum Stage: Equatable { case joining, whose, failed(String) }

    var body: some View {
        ZStack {
            Marquee.background.ignoresSafeArea()
            VStack(spacing: 20) {
                switch stage {
                case .joining:
                    MiruLoading(words: "Joining your family…", font: .title2.weight(.semibold)).frame(height: 1)
                case .whose:
                    Text("Whose is this?").font(.title.weight(.semibold))
                    ForEach(HubStore.shared.kids) { kid in button("\(kid.name)'s") { pick(.kid(kid.id)) } }
                    button("A parent's") { pick(.parent) }
                    button("Everyone's") { pick(.shared) }
                case .failed(let why):
                    Text("That didn't work").font(.title2.weight(.semibold))
                    Text(why).foregroundStyle(Marquee.dim).multilineTextAlignment(.center)
                    button("Close") { dismiss() }
                }
            }
            .foregroundStyle(.white)
            .padding(30)
            .frame(maxWidth: 440)
        }
        .preferredColorScheme(.dark)
        .task {
            do {
                stage = try await HubCloud.shared.join(code) ? .whose : .failed("No family has that code. Show it again on the other device and rescan.")
            } catch {
                stage = .failed("Miru couldn't reach iCloud. \(error.localizedDescription)")
            }
        }
    }

    private func button(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.headline).frame(maxWidth: .infinity, minHeight: 56).background(RoundedRectangle(cornerRadius: 14).fill(Marquee.raised))
        }
        .buttonStyle(QuietPressStyle())
    }

    private func pick(_ role: HubRole) {
        HubCloud.shared.setRole(role)
        Task {
            switch role {
            case .kid: await HubAlarms.shared.askPermission()
            default: _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            }
            dismiss()
        }
    }
}
