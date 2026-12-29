import CoreImage.CIFilterBuiltins
import SwiftUI

/// Sign-in with a link code. A grown-up types the code at plex.tv/link on a phone,
/// so nothing is ever typed into the TV and this app never sees a password.
struct TVSignInView: View {
    @Environment(AppModel.self) private var model
    @State private var code: String?
    @State private var trouble = false

    var body: some View {
        HStack(spacing: 110) {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 22) {
                    Image(systemName: "popcorn.fill")
                        .font(.system(size: 80))
                        .foregroundStyle(Color.sunshine)
                    Text(Edition.name)
                        .font(.kid(72))
                        .foregroundStyle(.white)
                }
                Text("A grown-up needs to connect Plex first.")
                    .font(.kid(36, .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                step(1, "On a phone, go to plex.tv/link")
                step(2, "Sign in to Plex")
                step(3, "Type this code")
                if let code {
                    HStack(spacing: 18) {
                        ForEach(Array(code.uppercased().enumerated()), id: \.offset) { _, letter in
                            Text(String(letter))
                                .font(.system(size: 96, weight: .heavy, design: .monospaced))
                                .foregroundStyle(Color.ink)
                                .frame(width: 120, height: 150)
                                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.sunshine))
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Code \(code.uppercased().map(String.init).joined(separator: " "))")
                    HStack(spacing: 14) {
                        ProgressView().tint(.white)
                        Text("Waiting for Plex…")
                            .font(.kid(28, .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                } else {
                    HStack(spacing: 14) {
                        ProgressView().tint(.white)
                        Text(trouble ? "Can't reach Plex. Trying again…" : "Getting a code…")
                            .font(.kid(30, .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            VStack(spacing: 22) {
                if let picture = Self.qrPicture(PlexAccountAPI.linkPage.absoluteString) {
                    Image(uiImage: picture)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 340, height: 340)
                        .padding(26)
                        .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(.white))
                        .accessibilityLabel("QR code for plex.tv/link")
                }
                Text("Or point a phone camera here")
                    .font(.kid(28, .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                TVLookAroundButton().padding(.top, 24)
                TVAboutButton().padding(.top, 10)
            }
        }
        .padding(TV.side)
        .task { await keepCodeFresh() }
    }

    private func step(_ number: Int, _ words: String) -> some View {
        HStack(spacing: 18) {
            Text("\(number)")
                .font(.kid(30))
                .foregroundStyle(Color.ink)
                .frame(width: 56, height: 56)
                .background(Circle().fill(Color.skyBlue))
            Text(words)
                .font(.kid(36, .bold))
                .foregroundStyle(.white)
        }
    }

    /// Shows a code and waits for it to be approved. A code that runs out is replaced with a new one.
    private func keepCodeFresh() async {
        while !Task.isCancelled {
            do {
                let pin = try await model.beginLinkSignIn()
                code = pin.code
                trouble = false
                try await model.finishSignIn(pin: pin)
                return
            } catch is CancellationError {
                return
            } catch PlexError.notSignedIn {
                // Nobody typed it in time. Make a new one.
                code = nil
            } catch {
                code = nil
                trouble = true
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    static func qrPicture(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 14, y: 14)),
              let picture = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: picture)
    }
}
