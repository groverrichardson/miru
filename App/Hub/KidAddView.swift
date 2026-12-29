import SwiftUI

/// Pictures to pick from, for tasks and lists.
struct PicturePicker: View {
    @Binding var picture: String
    static let choices = ["⭐️", "👕", "👚", "👟", "🧥", "🎒", "🍱", "🥪", "🥣", "🍎", "🥤", "🍽️", "🪥", "🦷", "🛁", "🚿", "🚽", "🧼", "🧽", "🧹", "🧺", "🧸", "🛏️", "🗑️", "🪟", "🪴", "🐶", "🐱", "📚", "📖", "✏️", "📝", "🔢", "🔬", "🎨", "✂️", "🎹", "🎵", "⚽️", "🚲", "🏃", "🚌", "🚗", "🏠", "🎮", "📺", "🌞", "🌙", "⏰", "💊", "💌", "❤️", "🎁", "🏆"]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
            ForEach(Self.choices.contains(picture) ? Self.choices : [picture] + Self.choices, id: \.self) { choice in
                Button { picture = choice } label: {
                    Text(choice)
                        .font(.system(size: 32))
                        .frame(width: 52, height: 52)
                        .background(RoundedRectangle(cornerRadius: 12).fill(choice == picture ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice == picture ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

/// A kid adds homework, a project in steps, or an extra chore. It waits for a parent unless they've
/// loosened that.
struct KidAddView: View {
    @Environment(\.dismiss) private var dismiss
    let kid: String

    private enum Kind: String, CaseIterable, Identifiable {
        case homework = "Homework", project = "Project", chore = "Extra chore"
        var id: String { rawValue }
    }

    @State private var kind: Kind = .homework
    @State private var title = ""
    @State private var picture = "✏️"
    @State private var due = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
    @State private var minutes = 20
    @State private var steps = ["", "", ""]

    private var store: HubStore { .shared }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("What is it?", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                }
                Section(kind == .homework ? "What's the homework?" : kind == .project ? "What's the project?" : "What will you do?") {
                    SpokenField(hint: kind == .homework ? "Say it, like Math page 12" : kind == .project ? "Say it, like Volcano poster" : "Say it, like Water the plants", text: $title)
                }
                if kind != .chore {
                    Section { DatePicker("When is it due?", selection: $due, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date) }
                }
                if kind == .homework {
                    Section { Stepper("About \(minutes) minutes", value: $minutes, in: 5...180, step: 5) }
                }
                if kind == .project {
                    Section {
                        ForEach(steps.indices, id: \.self) { index in SpokenField(hint: "Say step \(index + 1)", text: $steps[index]) }
                        Button("Add a step", systemImage: "plus") { steps.append("") }
                    } header: {
                        Text("What are the steps?")
                    } footer: {
                        Text("Miru spreads them out between now and the day it's due.")
                    }
                }
                Section("Pick a picture") { PicturePicker(picture: $picture) }
            }
            .navigationTitle("Add my own")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add") { add() }.disabled(!ready) }
            }
            .onChange(of: kind) { picture = kind == .homework ? "✏️" : kind == .project ? "🎨" : "⭐️" }
        }
    }

    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var realSteps: [String] { steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
    private var ready: Bool { !name.isEmpty && (kind != .project || !realSteps.isEmpty) }

    private func add() {
        let today = store.today, dueDay = HubDay.key(due)
        let approval: HubTask.Approval = (store.plan.kidSettings[kid]?.addsNeedApproval ?? true) ? .waiting : .approved
        func task(_ title: String, list: String) -> HubTask {
            HubTask(id: UUID().uuidString, listID: list, title: title, picture: picture, kids: [kid], once: true, from: today, addedBy: kid, approval: approval)
        }
        switch kind {
        case .homework:
            var made = task(name, list: "homework")
            made.due = dueDay
            made.minutes = minutes
            store.setTask(made)
        case .chore:
            var made = task(name, list: "extra")
            made.bonus = true
            store.setTask(made)
        case .project:
            let starts = HubPlan.spread(steps: realSteps.count, from: today, due: dueDay)
            for (index, step) in realSteps.enumerated() {
                var made = task(step, list: "homework")
                made.project = name
                made.from = starts[index]
                made.due = dueDay
                made.order = index
                store.setTask(made)
            }
        }
        Speaker.shared.say(approval == .waiting ? "I sent it! A grown-up will take a look." : "Added!")
        dismiss()
    }
}

/// Reminders a kid sets for themselves.
struct KidRemindersView: View {
    @Environment(\.dismiss) private var dismiss
    let kid: String
    @State private var editing: HubReminder?
    private var store: HubStore { .shared }

    private var mine: [HubReminder] { store.plan.reminders.values.filter { $0.kid == kid }.sorted { ($0.minutes, $0.text) < ($1.minutes, $1.text) } }

    var body: some View {
        NavigationStack {
            List {
                ForEach(mine) { reminder in
                    HStack(spacing: 14) {
                        Button { editing = reminder } label: {
                            HStack(spacing: 14) {
                                Text(reminder.picture).font(.system(size: 34))
                                VStack(alignment: .leading) {
                                    Text(reminder.text).font(.headline)
                                    Text(HubTime.text(reminder.minutes) + " · " + HubWords.days(reminder.days)).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Toggle("On", isOn: Binding(get: { reminder.on }, set: { on in
                            var changed = reminder
                            changed.on = on
                            store.setReminder(changed)
                        }))
                        .labelsHidden()
                    }
                }
                .onDelete { offsets in
                    let all = mine
                    offsets.forEach { store.removeReminder(all[$0]) }
                }
                Button("New reminder", systemImage: "plus") {
                    editing = HubReminder(id: UUID().uuidString, kid: kid, text: "", picture: "⏰", minutes: 16 * 60, days: HubDefaults.everyDay)
                }
            }
            .navigationTitle("My reminders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { ReminderEditor(reminder: $0) }
        }
    }
}

private struct ReminderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var reminder: HubReminder

    var body: some View {
        NavigationStack {
            Form {
                Section("What should it say?") { SpokenField(hint: "Say it, like Feed the fish", text: $reminder.text) }
                Section {
                    TimeRow(label: "When?", minutes: $reminder.minutes)
                    DayPicker(days: $reminder.days)
                }
                Section("Pick a picture") { PicturePicker(picture: $reminder.picture) }
            }
            .navigationTitle("Reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        HubStore.shared.setReminder(reminder)
                        dismiss()
                    }
                    .disabled(reminder.text.trimmingCharacters(in: .whitespaces).isEmpty || reminder.days.isEmpty)
                }
            }
        }
    }
}

/// A time of day kept as minutes after midnight.
struct TimeRow: View {
    let label: String
    @Binding var minutes: Int

    var body: some View {
        DatePicker(label, selection: Binding(
            get: { Calendar.current.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: Date()) ?? Date() },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        ), displayedComponents: .hourAndMinute)
    }
}

/// Seven round buttons, any number on at once.
struct DayPicker: View {
    @Binding var days: [Int]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...7, id: \.self) { day in
                let on = days.contains(day)
                Button {
                    days = on ? days.filter { $0 != day } : (days + [day]).sorted()
                } label: {
                    Text(Calendar.current.veryShortWeekdaySymbols[day - 1])
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(on ? Color.black : .primary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Circle().fill(on ? Color.accentColor : Color.primary.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
