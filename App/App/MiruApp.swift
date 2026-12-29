import SwiftUI

@main
struct MiruApp: App {
    @UIApplicationDelegateAdaptor(MarqueeAppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    /// Reconnects to downloads that kept going while the app was closed.
    private let downloads = DownloadCenter.shared

    var body: some Scene {
        WindowGroup {
            PublicRoot(model: model)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// Plays the logo animation on first open and after a long time away.
    @State private var intro = IntroGate()
    /// The first start's questions are answered.
    @State private var setUp = FirstStart.isDone || Sample.isOn

    @ViewBuilder private func shell(_ session: Session) -> some View {
        if session.isKid {
            MainShell()
                .environment(session)
                .id(ObjectIdentifier(session))
        } else {
            GrownUpShell()
                .environment(session)
                .id(ObjectIdentifier(session))
        }
    }

    var body: some View {
        @Bindable var model = model
        ZStack {
            SkyBackground()
            switch model.phase {
            case .launching:
                MiruLoading()
            case .signedOut:
                WelcomeView()
            case .pickingProfile:
                if setUp { ProfilePickerView() } else { FirstStartView { setUp = true } }
            case .connecting(let user):
                MiruLoading(words: "Hi \(user.title)!", backdrop: .grownUp, font: .system(size: 26, weight: .semibold))
            case .active(let session):
                if session.needsBirthday { AgeFirstView(user: session.user) } else { shell(session) }
            }
        }
        .overlay {
            if intro.showing {
                LaunchIntro { withAnimation(.easeOut(duration: 0.35)) { intro.finished() } }
                    .transition(.opacity)
            }
        }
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
