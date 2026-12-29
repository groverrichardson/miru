import SwiftUI

/// Number keys laid out like a phone, big enough to steer with the remote.
/// Focus starts on 5 so every key is at most two moves away. Only grown-up checks use it,
/// so it wears the grown-up look, the same as the phone's keypad.
struct TVKeypad: View {
    @Binding var typed: String
    var maxDigits = 4
    let onOK: () -> Void
    @FocusState private var focus: String?

    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "⌫", "0", "OK"]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(190), spacing: 26), count: 3), spacing: 26) {
            ForEach(keys, id: \.self) { key in
                Button { press(key) } label: {
                    Text(key)
                        .font(.system(size: 44, weight: .semibold))
                        .frame(width: 190, height: 110)
                }
                .buttonStyle(TVGTile())
                .focused($focus, equals: key)
                .accessibilityLabel(key == "⌫" ? "Delete" : key)
            }
        }
        .focusSection()
        .onAppear { focus = "5" }
        // The play button on the remote also means "done".
        .onPlayPauseCommand(perform: onOK)
    }

    private func press(_ key: String) {
        switch key {
        case "⌫": if !typed.isEmpty { typed.removeLast() }
        case "OK": onOK()
        default: if typed.count < maxDigits { typed += key }
        }
    }
}

/// The parent gate: a times problem too hard for a young kid. A new one after every miss.
/// Grown-up look, the same as the phone's.
struct TVMathLock: View {
    @Environment(\.dismiss) private var dismiss
    let onPass: () -> Void

    @State private var problem = MathProblem.random()
    @State private var typed = ""
    @State private var shake = false

    var body: some View {
        ZStack {
            TVGBackground()
            HStack(spacing: 120) {
                VStack(spacing: 30) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundStyle(Marquee.gold)
                    Text("Grown-ups only")
                        .font(.system(size: 52, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("What is \(problem.a) × \(problem.b)?")
                        .font(.system(size: 46, weight: .medium))
                        .foregroundStyle(Marquee.dim)
                    Text(typed.isEmpty ? " " : typed)
                        .font(.system(size: 72, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 420, height: 130)
                        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Marquee.raised))
                        .offset(x: shake ? -16 : 0)
                        .accessibilityLabel(typed.isEmpty ? "Answer, empty" : "Answer \(typed)")
                    Text("Press Back on the remote to leave")
                        .font(.callout)
                        .foregroundStyle(Marquee.faint)
                }
                TVKeypad(typed: $typed, onOK: check)
            }
        }
        .onExitCommand { dismiss() }
    }

    private func check() {
        if Int(typed) == problem.answer {
            dismiss()
            onPass()
        } else {
            typed = ""
            problem = .random()
            withAnimation(.default.repeatCount(3, autoreverses: true).speed(4)) { shake = true }
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                shake = false
            }
        }
    }
}

/// Asks for a Plex profile's own PIN with the same big keys.
struct TVPinEntry: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let onDone: (String) -> Void
    @State private var typed = ""

    var body: some View {
        ZStack {
            TVGBackground()
            HStack(spacing: 120) {
                VStack(spacing: 30) {
                    Text("\(name)'s PIN")
                        .font(.system(size: 52, weight: .semibold))
                        .foregroundStyle(.white)
                    HStack(spacing: 22) {
                        ForEach(0..<4, id: \.self) { index in
                            Circle()
                                .fill(index < typed.count ? Color.white : Color.white.opacity(0.18))
                                .frame(width: 46, height: 46)
                        }
                    }
                    .accessibilityLabel("\(typed.count) of 4 digits")
                }
                TVKeypad(typed: $typed) {
                    guard typed.count == 4 else { return }
                    dismiss()
                    onDone(typed)
                }
            }
        }
        .onExitCommand { dismiss() }
    }
}
