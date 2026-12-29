import SwiftUI

/// Daily screen time, in the Kids' Hub: how much is used, more time, and the limits.
struct HubTimeView: View {
    private var store: HubStore { .shared }

    var body: some View {
        let s = store.plan.settings
        List {
            ForEach(store.kids) { kid in
                Section(kid.name) { today(kid); limits(kid) }
            }
            Section {
                Toggle("Daily limit", isOn: setting(\.clockOn))
                if s.clockOn {
                    Toggle("Close Miru in the evening", isOn: Binding(get: { s.eveningStop != nil }, set: { on in store.updateSettings { $0.eveningStop = on ? 20 * 60 : nil } }))
                    if let stop = s.eveningStop {
                        DatePicker("Closes at", selection: Binding(
                            get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(stop * 60)) },
                            set: { time in
                                let c = Calendar.current.dateComponents([.hour, .minute], from: time)
                                store.updateSettings { $0.eveningStop = max(12 * 60, (c.hour ?? 0) * 60 + (c.minute ?? 0)) }
                            }), displayedComponents: .hourAndMinute)
                    }
                }
            } header: { Text("Everyone") } footer: {
                Text("Only on the kids' iPads and phones. TVs don't count. Learning time is free, and counting starts when it ends. Listening to podcasts and music doesn't count.")
            }
        }
        .navigationTitle("Screen time")
        .hubList()
        .refreshable { await HubCloud.shared.sync() }
    }

    @ViewBuilder
    private func today(_ kid: HubKid) -> some View {
        let plan = store.plan, day = store.today, used = plan.timeUsed(kid.id, day)
        let more = plan.moreTime(kid.id, day), extra = more.reduce(0) { $0 + max(0, $1.minutes) }
        LabeledContent("Used today", value: used < 60 ? "None yet" : ClockWords.text(used))
        if more.contains(where: { $0.minutes == ClockRules.More.restOfDay }) {
            LabeledContent("Today", value: "No limit")
        } else if extra > 0 { LabeledContent("Extra today", value: "\(extra) min") }
        if plan.isAskingForTime(kid.id, day) {
            HStack {
                Text("Asking for more time").foregroundStyle(Marquee.gold)
                Spacer()
                Button("Not now") { store.giveTime(0, kid: kid.id) }.buttonStyle(.bordered).tint(Color.coral)
            }
        }
        HStack {
            Text("Give")
            Spacer()
            Button("15 min") { store.giveTime(15, kid: kid.id) }
            Button("30 min") { store.giveTime(30, kid: kid.id) }
            Button("Rest of day") { store.giveTime(ClockRules.More.restOfDay, kid: kid.id) }
        }
        .buttonStyle(.bordered).tint(Color.mint).font(.subheadline.weight(.semibold))
    }

    @ViewBuilder
    private func limits(_ kid: HubKid) -> some View {
        let now = store.plan.limits(for: kid.id)
        Stepper("Weekdays  \(ClockWords.text(Double(now.weekday * 60)))", value: Binding(get: { now.weekday }, set: { value in store.updateKid(kid.id) { $0.weekdayLimit = value } }), in: 15...360, step: 15)
        Stepper("Weekends  \(ClockWords.text(Double(now.weekend * 60)))", value: Binding(get: { now.weekend }, set: { value in store.updateKid(kid.id) { $0.weekendLimit = value } }), in: 15...360, step: 15)
    }

    private func setting<T>(_ path: WritableKeyPath<HubSettings, T>) -> Binding<T> {
        Binding(get: { store.plan.settings[keyPath: path] }, set: { value in store.updateSettings { $0[keyPath: path] = value } })
    }
}

