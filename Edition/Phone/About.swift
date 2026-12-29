import SwiftUI

/// Privacy, help and credits, at the end of Parent Settings, so always behind the grown-up check.
struct AboutSection: View {
    var body: some View {
        Section {
            NavigationLink("Privacy") { ReadingText(text: AboutTexts.privacy).navigationTitle("Privacy") }
            NavigationLink("Help") { ReadingText(text: AboutTexts.help).navigationTitle("Help") }
            NavigationLink("Credits and licenses") { ReadingText(text: AboutTexts.credits).navigationTitle("Credits") }
        } header: {
            Text("About \(Edition.name)")
        } footer: {
            Text("\(Edition.name) works with Plex. It isn't made, checked or supported by Plex.")
        }
    }
}

/// One of the texts on its own, for before the sign-in.
struct ReadingPage: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let text: String

    var body: some View {
        NavigationStack {
            ReadingText(text: text)
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

private struct ReadingText: View {
    let text: String
    var body: some View {
        ScrollView {
            Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                .frame(maxWidth: 620, alignment: .leading).padding(24).frame(maxWidth: .infinity)
        }
        .textSelection(.enabled)
    }
}
