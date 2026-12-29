import SwiftUI

@main
struct MiruTVApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            TVPublicRoot(model: model)
        }
    }
}

struct TVRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// Plays the logo animation on first open and after a long time away. Same as the phone app.
    @State private var intro = IntroGate()

    @ViewBuilder private func shell(_ session: Session) -> some View {
        if session.isKid {
            TVShell()
                .environment(session)
                .id(ObjectIdentifier(session))
        } else {
            TVGrownUpShell()
                .environment(session)
                .id(ObjectIdentifier(session))
        }
    }

    var body: some View {
        ZStack {
            SkyBackground()
            switch model.phase {
            case .launching:
                MiruLoading()
            case .signedOut:
                TVSignInView()
            case .pickingProfile:
                TVProfilePickerView()
            case .connecting(let user):
                // Neutral, the same as the phone: the profile could be a grown-up's.
                MiruLoading(words: "Hi \(user.title)!", backdrop: .grownUp, font: .system(size: 52, weight: .semibold))
            case .active(let session):
                if session.needsBirthday { TVAgeFirstView(user: session.user) } else { shell(session) }
            }
        }
        .overlay(alignment: .topTrailing) { TVPairingCode() }
        .overlay {
            if intro.showing {
                TVLaunchIntro { withAnimation(.easeOut(duration: 0.35)) { intro.finished() } }
                    .transition(.opacity)
            }
        }
        // The sleep timer ran out: black over everything until a button is pressed.
        .overlay {
            if SleepTimer.shared.asleep {
                TVSleepScreen().transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 1), value: SleepTimer.shared.asleep)
        .onChange(of: scenePhase) {
            switch scenePhase {
            case .background:
                intro.left()
                model.left()
                // A break line mid-sentence stops with the screen.
                Speaker.shared.stop()
            case .active:
                intro.returned()
                model.returned()
                RemoteHost.shared.wake()
            default: break
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// The logo animation over the night sky, covering the app while it plays. Select, Play or Back skips it.
struct TVLaunchIntro: View {
    var onFinished: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            SkyBackground()
            PressPlayView(onFinished: onFinished)
                .frame(maxWidth: 1000)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onTapGesture(perform: onFinished)
        .onPlayPauseCommand(perform: onFinished)
        .onExitCommand(perform: onFinished)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Skips the opening animation")
    }
}
