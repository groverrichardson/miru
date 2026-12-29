import SafariServices
import SwiftUI

/// Sign-in happens on Plex's own page. This app never sees a password.
struct SignInView: View {
    @Environment(AppModel.self) private var model
    @State private var authPage: AuthPage?
    @State private var working = false

    private struct AuthPage: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        VStack(spacing: 26) {
            Image(systemName: "popcorn.fill")
                .font(.system(size: 84))
                .foregroundStyle(Color.sunshine)
            Text(Edition.name)
                .font(.kid(44))
                .foregroundStyle(.white)
            Text("A grown-up needs to connect your Plex account first.")
                .font(.kid(19, .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            Button(action: signIn) {
                HStack(spacing: 12) {
                    if working { ProgressView().tint(Color.ink) }
                    Text(working ? "Waiting for Plex…" : "Sign in with Plex")
                }
                .font(.kid(22))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 34)
                .padding(.vertical, 18)
                .background(Capsule().fill(Color.sunshine))
            }
            .buttonStyle(BouncyButtonStyle())
            .disabled(working)
        }
        .padding(32)
        .frame(maxWidth: 520)
        .sheet(item: $authPage) { page in
            SafariPage(url: page.url).ignoresSafeArea()
        }
    }

    private func signIn() {
        working = true
        Task {
            do {
                let (pin, url) = try await model.beginSignIn()
                authPage = AuthPage(url: url)
                try await model.finishSignIn(pin: pin)
            } catch {
                model.errorMessage = error.localizedDescription
            }
            authPage = nil
            working = false
        }
    }
}

private struct SafariPage: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
