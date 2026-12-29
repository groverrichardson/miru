import SwiftUI

/// "Who's watching?" Big faces in a row. Grown-ups see this too, so it wears the neutral
/// grown-up look rather than the kids' candy colors, the same as the phone's.
struct TVProfilePickerView: View {
    @Environment(AppModel.self) private var model
    @State private var pinFor: PlexHomeUser?
    @State private var grownUpWaiting: PlexHomeUser?
    @State private var passcodeFor: PlexHomeUser?
    @State private var setupFor: PlexHomeUser?
    @State private var firstTimeFor: PlexHomeUser?
    @State private var showGate = false
    @State private var showParentMenu = false
    @State private var busy: PlexHomeUser?

    var body: some View {
        ZStack {
        TVGBackground()
        VStack(spacing: 50) {
            Text("Who's watching?")
                .font(.system(size: 60, weight: .semibold))
                .foregroundStyle(.white)
            if model.users.isEmpty {
                MiruLoading(words: model.profilesFailed ? "Can't reach Plex right now. Still trying." : nil).frame(height: 1)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 300), spacing: 50)], spacing: 60) {
                ForEach(model.users) { user in
                    VStack(spacing: 22) {
                        Button { pick(user) } label: { face(user) }
                            .buttonStyle(TVFocusStyle(corner: 120, scale: 1.12))
                            .disabled(busy != nil)
                            .accessibilityLabel(user.title)
                        Text(user.title)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Marquee.dim)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: 1500)
            .focusSection()
            Button { showGate = true } label: {
                Label("Grown-ups", systemImage: "lock.fill")
                    .font(.headline)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 16)
            }
            .buttonStyle(TVGTile(corner: 40))
            TVLeaveSampleButton()
        }
        .padding(TV.side)
        }
        // The same screen that follows, so the icon is already in place when the profile opens.
        .overlay {
            if let busy { MiruLoading(words: "Hi \(busy.title)!", backdrop: .grownUp, font: .system(size: 52, weight: .semibold)) }
        }
        .task { await model.keepTryingProfiles() }
        .fullScreenCover(isPresented: $showGate) {
            TVParentGate { showParentMenu = true }
        }
        .fullScreenCover(item: $grownUpWaiting) { user in
            TVMathLock {
                GrownUpCheck.passed()
                enter(user)
            }
        }
        .fullScreenCover(item: $passcodeFor) { user in
            TVPasscodeEntry(
                title: "Hi \(user.title.split(separator: " ").first.map(String.init) ?? user.title)!",
                subtitle: "Type your passcode",
                check: { GrownUpCheck.hash($0, profile: user.uuid) == model.rules.rules(for: user.uuid).passcodeHash },
                onPass: { _ in
                    GrownUpCheck.passed()
                    enter(user)
                },
                alternative: ("Forgot it? Answer a math question", {
                    passcodeFor = nil
                    Task { @MainActor in grownUpWaiting = user }
                })
            )
        }
        // The first time: one math question (so a kid can't set it), then pick how the profile opens.
        .fullScreenCover(item: $firstTimeFor) { user in
            TVMathLock {
                GrownUpCheck.passed()
                Task { @MainActor in setupFor = user }
            }
        }
        .fullScreenCover(item: $setupFor) { user in
            TVAdultLockSetup(user: user) { enter(user) }
        }
        .fullScreenCover(item: $pinFor) { user in
            TVPinEntry(name: user.title) { pin in choose(user, pin: pin) }
        }
        .confirmationDialog("Grown-ups", isPresented: $showParentMenu, titleVisibility: .visible) {
            Button("Sign out of Plex", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Settings for each kid live in the app on a phone or iPad.")
        }
    }

    private func face(_ user: PlexHomeUser) -> some View {
        AsyncImage(url: user.thumb.flatMap(URL.init)) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Marquee.raised
                    Text(String(user.title.prefix(1)))
                        .font(.system(size: 100, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: 240, height: 240)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 3))
        .overlay(alignment: .bottomTrailing) {
            if user.protected {
                Image(systemName: "lock.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(Circle().fill(Marquee.raised))
            }
        }
    }

    private func pick(_ user: PlexHomeUser) {
        guard model.mode(for: user) == .grownUp else {
            enter(user)
            return
        }
        // Grown-up profiles open the way their owner chose. A check passed a few seconds ago
        // (leaving a kid's profile, say) counts, so it isn't asked twice.
        switch model.rules.rules(for: user.uuid).lock {
        case nil:
            if GrownUpCheck.isFresh { setupFor = user } else { firstTimeFor = user }
        case .some(.none):
            enter(user)
        case .some(.math):
            if GrownUpCheck.isFresh { enter(user) } else { grownUpWaiting = user }
        case .some(.passcode):
            if GrownUpCheck.isFresh { enter(user) } else { passcodeFor = user }
        }
    }

    private func enter(_ user: PlexHomeUser) {
        if user.protected {
            pinFor = user
        } else {
            choose(user, pin: nil)
        }
    }

    private func choose(_ user: PlexHomeUser, pin: String?) {
        busy = user
        Task {
            do {
                try await model.choose(user, pin: pin)
            } catch {
                model.errorMessage = error.localizedDescription
            }
            busy = nil
        }
    }
}
