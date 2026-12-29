import SwiftUI

struct ParentGateView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let onPass: () -> Void
    /// Called first, with the parent whose passcode it was. Nil after the math question.
    var onParent: ((String?) -> Void)?
    /// False when this sits inside another screen that decides what happens next.
    var closesOnPass = true
    /// When a grown-up has a passcode, the passcode pad shows first and math is the fallback.
    @State private var usePasscode: Bool?

    var body: some View {
        if onlyHubPasscode || usePasscode ?? GrownUpCheck.anyPasscode(rules: model.rules) {
            PasscodeView(
                title: "Grown-ups only",
                subtitle: "Type a grown-up passcode",
                check: { GrownUpCheck.matchesAnyGrownUp($0, rules: model.rules) || HubFamily.passcodeHash($0) == hubPasscode },
                onPass: { code in
                    GrownUpCheck.passed()
                    // It was the hub's own passcode: the hub doesn't need to ask again.
                    if HubFamily.passcodeHash(code) == hubPasscode { HubGate.passed() }
                    onParent?(model.parentName(for: code))
                    onPass()
                },
                alternative: onlyHubPasscode ? nil : ("Use a math question instead", { usePasscode = false }),
                closesOnPass: closesOnPass
            )
        } else {
            mathGate
        }
    }

    private var hubPasscode: String? { HubStore.shared.plan.settings.passcodeHash }

    /// On a kid's own iPad the hub passcode is the only way through. A kid can get good at math.
    private var onlyHubPasscode: Bool { HubCloud.shared.kid != nil && hubPasscode != nil }

    @State private var problem = MathProblem.random()
    @State private var typed = ""
    @State private var wrongTries = 0
    @State private var shake = false

    private var mathGate: some View {
        ZStack {
            Marquee.background.ignoresSafeArea()
            VStack(spacing: 22) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(Circle().fill(Marquee.surface))
                    }
                    .accessibilityLabel("Close")
                }
                Text("Grown-ups only")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                Text("What is \(problem.a) × \(problem.b)?")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Marquee.dim)
                Text(typed.isEmpty ? " " : typed)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: 260)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Marquee.raised))
                    .offset(x: shake ? -10 : 0)
                    .accessibilityLabel(typed.isEmpty ? "Answer, empty" : "Answer \(typed)")
                keypad
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: 420)
        }
    }

    private var keypad: some View {
        let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "⌫", "0", "OK"]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(keys, id: \.self) { key in
                Button { press(key) } label: {
                    Text(key)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(key == "OK" ? Marquee.background : .white)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(RoundedRectangle(cornerRadius: 18).fill(key == "OK" ? Color.white : Marquee.raised))
                }
                .buttonStyle(QuietPressStyle())
                .accessibilityLabel(key == "⌫" ? "Delete" : key)
            }
        }
    }

    private func press(_ key: String) {
        switch key {
        case "⌫":
            if !typed.isEmpty { typed.removeLast() }
        case "OK":
            if Int(typed) == problem.answer {
                GrownUpCheck.passed()
                if closesOnPass { dismiss() }
                onParent?(nil)
                onPass()
            } else {
                wrongTries += 1
                typed = ""
                // A new problem after each miss, so guessing doesn't get anywhere.
                problem = .random()
                withAnimation(.default.repeatCount(3, autoreverses: true).speed(4)) { shake = true }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    shake = false
                }
            }
        default:
            if typed.count < 4 { typed += key }
        }
    }
}
