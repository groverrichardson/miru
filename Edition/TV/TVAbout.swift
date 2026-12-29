import SwiftUI

/// Privacy and credits on Apple TV, on the sign-in page and on a grown-up's profile page.
struct TVAboutButton: View {
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            Label("Privacy and credits", systemImage: "hand.raised.fill").font(.headline).padding(.horizontal, 30).padding(.vertical, 16)
        }
        .buttonStyle(TVGTile(corner: 40))
        .fullScreenCover(isPresented: $showing) { TVAboutPage() }
    }
}

/// Every part takes the remote's focus, because that's what scrolls a page on Apple TV. Back closes it.
private struct TVAboutPage: View {
    private struct Part: Identifiable { let id: Int; let text: AttributedString }
    private static let parts: [Part] = (AboutTexts.privacy + "\n\n" + AboutTexts.credits)
        .components(separatedBy: "\n\n").enumerated().map { index, text in
            Part(id: index, text: (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
        }

    var body: some View {
        ZStack {
            TVGBackground()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Text("Privacy and credits").font(.system(size: 60, weight: .semibold)).foregroundStyle(.white).padding(.leading, 30)
                    ForEach(Self.parts) { TVAboutPart(text: $0.text) }
                }
                .frame(maxWidth: 1300).frame(maxWidth: .infinity).padding(.vertical, 60)
            }
        }
    }
}

private struct TVAboutPart: View {
    let text: AttributedString
    @FocusState private var focused: Bool
    var body: some View {
        Text(text).font(.system(size: 31)).foregroundStyle(.white.opacity(focused ? 1 : 0.7))
            .frame(maxWidth: .infinity, alignment: .leading).padding(30)
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.white.opacity(focused ? 0.1 : 0)))
            .focusable().focused($focused)
    }
}
