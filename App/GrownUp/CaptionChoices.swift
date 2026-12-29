import SwiftUI

/// What the player hands the captions picker: the file in use and how to look up and keep another.
struct CaptionFixer {
    /// Release name of the caption file Plex downloaded for this title, if any.
    let currentName: String?
    let load: () async -> [CaptionMatch.Ranked]
    /// Keeps the file on the server and shows it. Returns whether its length lines up with the video,
    /// or nil when it couldn't be kept.
    let pick: (OnlineSubtitle) async -> Bool?
}

/// Every English caption file online for this title, the ones made for this video first.
/// Picking one replaces the old file on the server, so every device gets the fix.
struct CaptionChoices: View {
    let fixer: CaptionFixer

    @Environment(\.dismiss) private var dismiss
    @State private var choices: [CaptionMatch.Ranked]?
    @State private var working: String?
    @State private var note: String?

    var body: some View {
        List {
            if let choices {
                if choices.isEmpty {
                    Text("No other English captions online for this one.").foregroundStyle(Marquee.dim)
                } else {
                    let likely = choices.filter(\.likely)
                    let unlikely = choices.filter { !$0.likely }
                    if !likely.isEmpty {
                        Section {
                            ForEach(Array(likely.enumerated()), id: \.element.id) { index, choice in
                                row(choice, best: index == 0)
                            }
                        } footer: {
                            Text("Names closest to your video file come first. Their timing usually matches best.")
                        }
                    }
                    if !unlikely.isEmpty {
                        Section("Probably for something else") {
                            ForEach(unlikely) { row($0, best: false) }
                        }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Looking online…").foregroundStyle(Marquee.dim)
                }
            }
            if let note {
                Section { Text(note).foregroundStyle(.white) }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Caption Files")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(working != nil)
        .task {
            if choices == nil { choices = await fixer.load() }
        }
    }

    private func row(_ choice: CaptionMatch.Ranked, best: Bool) -> some View {
        Button {
            use(choice)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(choice.file.name)
                        .font(.subheadline)
                        .foregroundStyle(choice.likely ? .white : Marquee.dim)
                        .lineLimit(2)
                    if best {
                        Text("Best match for your file").font(.caption.weight(.semibold)).foregroundStyle(Marquee.gold)
                    } else if let problem = choice.problem {
                        Text(problem).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 8)
                if working == choice.id {
                    ProgressView()
                } else if isCurrent(choice) {
                    Image(systemName: "checkmark").foregroundStyle(Marquee.gold)
                }
            }
        }
    }

    private func isCurrent(_ choice: CaptionMatch.Ranked) -> Bool {
        guard let current = fixer.currentName else { return false }
        return choice.file.title == current
    }

    private func use(_ choice: CaptionMatch.Ranked) {
        guard working == nil, !isCurrent(choice) else { return }
        working = choice.id
        note = nil
        Task {
            let fits = await fixer.pick(choice.file)
            working = nil
            switch fits {
            case .some(true):
                dismiss()
            case .some(false):
                note = "Switched, but this file's length doesn't line up with the video. If the words don't match, try another."
            case .none:
                note = "Couldn't get that file right now. Try another."
            }
        }
    }
}

/// Earlier and Later buttons for captions that are right but out of step with the voices.
struct CaptionTiming: View {
    let delay: Double
    let onNudge: (Double?) -> Void

    var body: some View {
        HStack {
            Button { onNudge(-0.5) } label: {
                Label("Earlier", systemImage: "backward.fill")
            }
            .buttonStyle(.borderless)
            Spacer()
            VStack(spacing: 2) {
                Text(label).font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(.white)
                if delay != 0 {
                    Button("Reset") { onNudge(nil) }.font(.caption).buttonStyle(.borderless)
                }
            }
            Spacer()
            Button { onNudge(0.5) } label: {
                Label("Later", systemImage: "forward.fill").labelStyle(TrailingIcon())
            }
            .buttonStyle(.borderless)
        }
        .tint(Marquee.gold)
    }

    private var label: String {
        if delay == 0 { return "As the file has it" }
        return String(format: "%@%.1f s", delay > 0 ? "+" : "−", abs(delay))
    }

    private struct TrailingIcon: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 6) { configuration.title; configuration.icon }
        }
    }
}
