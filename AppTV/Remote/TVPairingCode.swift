import SwiftUI

/// The 4-digit code a phone types the first time it works this TV as a remote.
/// Sits in the top corner over everything, and never takes the remote's focus.
struct TVPairingCode: View {
    private var host: RemoteHost { RemoteHost.shared }

    var body: some View {
        if let code = host.pairingCode {
            VStack(alignment: .leading, spacing: 10) {
                Label("Phone remote", systemImage: "iphone.gen3.radiowaves.left.and.right")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Text(code.map(String.init).joined(separator: " "))
                    .font(.system(size: 76, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text("Type this on \(host.pairingPhone ?? "your phone")")
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 28)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 2))
            .padding(60)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        }
    }
}
