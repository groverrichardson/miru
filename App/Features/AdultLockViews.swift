import SwiftUI

/// Four-digit passcode entry with a number pad.
struct PasscodeView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    var subtitle: String?
    /// Returns true when the code is right.
    let check: (String) -> Bool
    let onPass: (String) -> Void
    /// Shown as a small link, for switching to the math question instead.
    var alternative: (label: String, action: () -> Void)?
    /// False when this sits inside another screen that decides what happens next.
    var closesOnPass = true

    /// Off while a passcode is being picked, where "wrong" only means the two didn't match.
    var countsGuesses = true
    /// False when there's nowhere to go back to.
    var canClose = true

    @State private var typed = ""
    @State private var shake = false
    @State private var wait = 0

    var body: some View {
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
                    .opacity(canClose ? 1 : 0).disabled(!canClose).accessibilityHidden(!canClose)
                }
                Text(title).font(.system(size: 28, weight: .semibold)).foregroundStyle(.white).multilineTextAlignment(.center)
                if let subtitle { Text(subtitle).font(.system(size: 18, weight: .medium)).foregroundStyle(Marquee.dim).multilineTextAlignment(.center) }
                HStack(spacing: 18) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < typed.count ? Color.white : Color.white.opacity(0.18))
                            .frame(width: 20, height: 20)
                    }
                }
                .offset(x: shake ? -10 : 0)
                .accessibilityLabel("\(typed.count) of 4 digits")
                if wait > 0 {
                    Text("Too many tries. Wait \(wait > 90 ? "\((wait + 59) / 60) minutes" : "\(wait) seconds").")
                        .font(.system(size: 18, weight: .medium)).foregroundStyle(Marquee.gold)
                }
                keypad.disabled(wait > 0).opacity(wait > 0 ? 0.4 : 1)
                if let alternative {
                    Button(alternative.label, action: alternative.action)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: 420)
        }
        .task {
            while countsGuesses, !Task.isCancelled {
                wait = PasscodeGuesses.waitNow()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var keypad: some View {
        let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "", "0", "⌫"]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                if key.isEmpty {
                    Color.clear.frame(minHeight: 60)
                } else {
                    Button { press(key) } label: {
                        Text(key)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Marquee.raised))
                    }
                    .buttonStyle(QuietPressStyle())
                    .accessibilityLabel(key == "⌫" ? "Delete" : key)
                }
            }
        }
    }

    private func press(_ key: String) {
        if key == "⌫" {
            if !typed.isEmpty { typed.removeLast() }
            return
        }
        guard typed.count < 4, !countsGuesses || PasscodeGuesses.waitNow() == 0 else { return }
        typed += key
        guard typed.count == 4 else { return }
        let code = typed
        if check(code) {
            if countsGuesses { PasscodeGuesses.right() }
            if closesOnPass { dismiss() }
            typed = ""
            onPass(code)
        } else {
            if countsGuesses {
                PasscodeGuesses.missedNow()
                wait = PasscodeGuesses.waitNow()
            }
            withAnimation(.default.repeatCount(3, autoreverses: true).speed(4)) { shake = true }
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                shake = false
                typed = ""
            }
        }
    }
}

/// The first time a grown-up opens their profile (or from their profile menu later):
/// pick how it opens. Passcode asks for the digits twice.
struct AdultLockSetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let user: PlexHomeUser
    let onDone: () -> Void

    @State private var choosingPasscode = false
    @State private var firstTry: String?

    var body: some View {
        ZStack {
            Marquee.background.ignoresSafeArea()
            if choosingPasscode {
                PasscodeView(
                    title: firstTry == nil ? "Pick a 4-digit passcode" : "Type it once more",
                    subtitle: firstTry == nil ? nil : "So we know it's right",
                    check: { code in firstTry == nil || code == firstTry },
                    onPass: { code in
                        if firstTry == nil { firstTry = code } else { save(.passcode, code: code) }
                    },
                    closesOnPass: false,
                    countsGuesses: false
                )
                .id(firstTry ?? "first")
            } else {
                VStack(spacing: 18) {
                    Text("How should \(firstName)'s profile open?")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Text("Kids can't open a locked grown-up profile. You can change this later from your profile picture.")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                    choice(.passcode, symbol: "lock.fill", detail: "A 4-digit code only you know.")
                    choice(.math, symbol: "function", detail: "A hard times question.")
                    choice(.none, symbol: "lock.open.fill", detail: "Opens straight away. Kids could open it too.")
                }
                .padding(24)
                .frame(maxWidth: 460)
            }
        }
    }

    private var firstName: String { user.title.split(separator: " ").first.map(String.init) ?? user.title }

    private func choice(_ lock: AdultLock, symbol: String, detail: String) -> some View {
        Button {
            if lock == .passcode {
                firstTry = nil
                choosingPasscode = true
            } else {
                save(lock, code: nil)
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lock.label).font(.system(size: 20, weight: .semibold))
                    Text(detail).font(.system(size: 14, weight: .medium)).opacity(0.75)
                }
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 14).fill(Marquee.surface))
        }
        .buttonStyle(QuietPressStyle())
    }

    private func save(_ lock: AdultLock, code: String?) {
        model.rules.update(user.uuid) { rules in
            rules.lock = lock
            rules.passcodeHash = code.map { GrownUpCheck.hash($0, profile: user.uuid) }
        }
        GrownUpCheck.passed()
        dismiss()
        onDone()
    }
}

/// The grown-up screens' press: a slight dim and shrink, no bounce.
struct QuietPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
