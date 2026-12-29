import SwiftUI

/// "Who's watching?" Big faces, one tap. Grown-ups see this too, so it wears the neutral
/// grown-up look rather than the kids' candy colors.
struct ProfilePickerView: View {
    @Environment(AppModel.self) private var model
    @State private var pinFor: PlexHomeUser?
    @State private var pin = ""
    @State private var showGate = false
    @State private var showSettings = false
    @State private var busy: PlexHomeUser?
    @State private var grownUpWaiting: PlexHomeUser?
    @State private var passcodeFor: PlexHomeUser?
    @State private var setupFor: PlexHomeUser?
    @State private var firstTimeFor: PlexHomeUser?
    @State private var downloadsGate = false
    @State private var showDownloads = false

    var body: some View {
        KidMetricsReader {
            ZStack {
            Marquee.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 30) {
                    Text("Who's watching?")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.top, 40)
                    if model.users.isEmpty {
                        MiruLoading(words: model.profilesFailed ? "Can't reach Plex right now. Still trying." : nil).frame(height: 1)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 190), spacing: 22)], spacing: 26) {
                        ForEach(model.users) { user in
                            Button { pick(user) } label: {
                                face(user)
                            }
                            .buttonStyle(ProfileFaceStyle())
                            .disabled(busy != nil)
                        }
                    }
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 90)
            }
            }
            .overlay(alignment: .bottomTrailing) {
                Button { showGate = true } label: {
                    Label(model.rules.pendingRequests.isEmpty ? "Parents" : "Parents · \(model.rules.pendingRequests.count) new", systemImage: model.rules.pendingRequests.isEmpty ? "lock.fill" : "star.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Marquee.dim)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Marquee.surface))
                }
                .padding(22)
            }
            .overlay(alignment: .bottomLeading) {
                // Grown-ups' downloads play with no server, so they're reachable from here too.
                if DownloadCenter.shared.hasFinished {
                    Button { downloadsGate = true } label: {
                        Label("Downloads", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Marquee.dim)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Marquee.surface))
                    }
                    .padding(22)
                }
            }
        }
        // The same screen that follows, so the icon is already in place when the profile opens.
        .overlay {
            if let busy { MiruLoading(words: "Hi \(busy.title)!", backdrop: .grownUp, font: .system(size: 26, weight: .semibold)) }
        }
        .task { await model.keepTryingProfiles() }
        .sheet(isPresented: $downloadsGate) {
            ParentGateView { showDownloads = true }
        }
        .fullScreenCover(isPresented: $showDownloads) {
            OfflineDownloadsScreen()
        }
        .sheet(isPresented: $showGate) {
            ParentGateView { showSettings = true }
        }
        .sheet(isPresented: $showSettings) {
            ParentSettingsView()
        }
        .sheet(item: $grownUpWaiting) { user in
            ParentGateView { enter(user) }
        }
        .sheet(item: $passcodeFor) { user in
            PasscodeView(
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
        .sheet(item: $firstTimeFor) { user in
            ParentGateView { Task { @MainActor in setupFor = user } }
        }
        .sheet(item: $setupFor) { user in
            AdultLockSetupView(user: user) { enter(user) }
        }
        .alert("Enter PIN", isPresented: Binding(get: { pinFor != nil }, set: { if !$0 { pinFor = nil } })) {
            SecureField("PIN", text: $pin).keyboardType(.numberPad)
            Button("OK") {
                if let user = pinFor { choose(user, pin: pin) }
                pin = ""
            }
            Button("Cancel", role: .cancel) { pin = "" }
        } message: {
            Text(pinFor.map { "\($0.title)'s profile has a PIN." } ?? "")
        }
    }

    private func face(_ user: PlexHomeUser) -> some View {
        VStack(spacing: 12) {
            AsyncImage(url: user.thumb.flatMap(URL.init)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    ZStack {
                        Marquee.raised
                        Text(String(user.title.prefix(1)))
                            .font(.system(size: 52, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(width: 130, height: 130)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 2))
            .overlay(alignment: .bottomTrailing) {
                if user.protected {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(Circle().fill(Marquee.raised))
                }
            }
            Text(user.title)
                .font(.headline)
                .foregroundStyle(Marquee.dim)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(user.title)
    }

    private func pick(_ user: PlexHomeUser) {
        guard model.mode(for: user) == .grownUp else {
            enter(user)
            return
        }
        // Grown-up profiles open the way their owner chose. A check passed in the last
        // few seconds (leaving a kid's profile, say) counts, so it isn't asked twice.
        let lock = model.rules.rules(for: user.uuid).lock
        switch lock {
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

/// A quiet press: the face dims and shrinks a touch, no bounce.
private struct ProfileFaceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
