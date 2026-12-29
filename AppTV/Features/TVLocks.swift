import SwiftUI

/// Four-digit passcode entry for the remote. Checks itself when the fourth digit goes in.
/// Grown-up look, the same as the phone's passcode pad.
struct TVPasscodeEntry: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    var subtitle: String?
    let check: (String) -> Bool
    let onPass: (String) -> Void
    var alternative: (label: String, action: () -> Void)?
    var closesOnPass = true

    @State private var typed = ""
    @State private var shake = false

    var body: some View {
        ZStack {
            TVGBackground()
            HStack(spacing: 120) {
                VStack(spacing: 30) {
                    Image(systemName: "lock.fill").font(.system(size: 56, weight: .semibold)).foregroundStyle(Marquee.gold)
                    Text(title).font(.system(size: 52, weight: .semibold)).foregroundStyle(.white).multilineTextAlignment(.center)
                    if let subtitle { Text(subtitle).font(.system(size: 32, weight: .medium)).foregroundStyle(Marquee.dim) }
                    HStack(spacing: 22) {
                        ForEach(0..<4, id: \.self) { index in
                            Circle()
                                .fill(index < typed.count ? Color.white : Color.white.opacity(0.18))
                                .frame(width: 46, height: 46)
                        }
                    }
                    .offset(x: shake ? -16 : 0)
                    .accessibilityLabel("\(typed.count) of 4 digits")
                    if let alternative {
                        Button(action: alternative.action) {
                            Text(alternative.label)
                                .font(.headline)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 16)
                        }
                        .buttonStyle(TVGTile(corner: 40))
                    }
                }
                TVKeypad(typed: $typed, maxDigits: 4) { attempt() }
            }
        }
        .onChange(of: typed) { _, now in if now.count == 4 { attempt() } }
        .onExitCommand { dismiss() }
    }

    private func attempt() {
        guard typed.count == 4 else { return }
        let code = typed
        if check(code) {
            typed = ""
            if closesOnPass { dismiss() }
            onPass(code)
        } else {
            withAnimation(.default.repeatCount(3, autoreverses: true).speed(4)) { shake = true }
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                shake = false
                typed = ""
            }
        }
    }
}

/// The grown-ups check in front of anything kids shouldn't do: a grown-up's passcode when
/// one is set (math as the fallback), else the math question.
struct TVParentGate: View {
    @Environment(AppModel.self) private var model
    let onPass: () -> Void
    @State private var usePasscode: Bool?

    var body: some View {
        if usePasscode ?? GrownUpCheck.anyPasscode(rules: model.rules) {
            TVPasscodeEntry(
                title: "Grown-ups only",
                subtitle: "Type a grown-up passcode",
                check: { GrownUpCheck.matchesAnyGrownUp($0, rules: model.rules) },
                onPass: { _ in
                    GrownUpCheck.passed()
                    onPass()
                },
                alternative: ("Use a math question instead", { usePasscode = false })
            )
        } else {
            TVMathLock {
                GrownUpCheck.passed()
                onPass()
            }
        }
    }
}

/// The first time a grown-up opens their profile (or later from the profile tab):
/// how should it open? Passcode asks for the digits twice. Grown-up look, like the phone's.
struct TVAdultLockSetup: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let user: PlexHomeUser
    let onDone: () -> Void
    @State private var choosingPasscode = false
    @State private var firstTry: String?

    var body: some View {
        ZStack {
            TVGBackground()
            if choosingPasscode {
                TVPasscodeEntry(
                    title: firstTry == nil ? "Pick a 4-digit passcode" : "Type it once more",
                    subtitle: firstTry == nil ? nil : "So we know it's right",
                    check: { code in firstTry == nil || code == firstTry },
                    onPass: { code in
                        if firstTry == nil { firstTry = code } else { save(.passcode, code: code) }
                    },
                    closesOnPass: false
                )
                .id(firstTry ?? "first")
            } else {
                VStack(spacing: 34) {
                    Text("How should \(firstName)'s profile open?").font(.system(size: 52, weight: .semibold)).foregroundStyle(.white)
                    Text("Kids can't open a locked grown-up profile.")
                        .font(.system(size: 30, weight: .medium)).foregroundStyle(Marquee.dim)
                    HStack(spacing: 40) {
                        choice(.passcode, symbol: "lock.fill", detail: "A 4-digit code only you know")
                        choice(.math, symbol: "function", detail: "A hard times question")
                        choice(.none, symbol: "lock.open.fill", detail: "Opens straight away")
                    }
                    .focusSection()
                }
            }
        }
        .onExitCommand { dismiss() }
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
            VStack(spacing: 18) {
                Image(systemName: symbol).font(.system(size: 56, weight: .semibold))
                Text(lock.label).font(.system(size: 34, weight: .semibold))
                Text(detail).font(.system(size: 22, weight: .medium)).opacity(0.75).multilineTextAlignment(.center)
            }
            .frame(width: 400, height: 300)
        }
        .buttonStyle(TVGTile(corner: 24))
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

/// Hold on a kid's poster or card: a grown-up can mark it watched or unwatched for that kid.
/// The grown-ups check sits in front, so kids can't change their own watch history.
struct TVParentWatchMenu: ViewModifier {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    let item: PlexItem
    @State private var pending: Bool?
    @State private var showGate = false

    private var partlyWatched: Bool {
        if item.isShow { return (item.viewedLeafCount ?? 0) > 0 && !item.isWatched }
        return item.progress != nil
    }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if item.isPlayable {
                    Button("Start from the beginning", systemImage: "arrow.counterclockwise") { router.play(item, session: session, startOver: true) }
                }
                if item.isShow {
                    Button("Shuffle", systemImage: "shuffle") { router.shuffle(show: item, session: session) }
                }
                if item.isShow || item.isPlayable {
                    Button("Add to my playlist", systemImage: "text.badge.plus") { router.addingToPlaylist = item }
                }
                if !item.isWatched {
                    Button("Grown-ups: Mark as Watched", systemImage: "checkmark.circle") { ask(true) }
                }
                if item.isWatched || partlyWatched {
                    Button("Grown-ups: Mark as Unwatched", systemImage: "circle") { ask(false) }
                }
            }
            .fullScreenCover(isPresented: $showGate) {
                TVParentGate { apply() }
            }
    }

    private func ask(_ watched: Bool) {
        pending = watched
        if GrownUpCheck.isFresh { apply() } else { showGate = true }
    }

    private func apply() {
        guard let watched = pending else { return }
        pending = nil
        Task {
            if watched {
                await session.api.markWatched(ratingKey: item.ratingKey)
            } else {
                await session.api.markUnwatched(ratingKey: item.ratingKey)
            }
            router.refreshTick += 1
            router.marksTick += 1
        }
    }
}

extension View {
    func tvParentWatchMenu(_ item: PlexItem) -> some View {
        modifier(TVParentWatchMenu(item: item))
    }
}
