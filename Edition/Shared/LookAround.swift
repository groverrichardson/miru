import SwiftUI

/// Goes in and out of the made-up family, from any screen.
struct LookAround {
    var start: @MainActor () -> Void = {}
    var end: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    @Entry var lookAround = LookAround()
}

/// Holds the real app model and, while somebody looks around, the made-up one. Every screen below starts fresh when
/// it changes, so nothing of one is left in the other.
struct EditionRoot<Content: View>: View {
    let model: AppModel
    @ViewBuilder let content: (AppModel) -> Content
    @State private var sample: AppModel?

    var body: some View {
        let shown = sample ?? model
        content(shown)
            .environment(shown)
            .environment(\.lookAround, LookAround(start: start, end: end))
            .id(ObjectIdentifier(shown))
            .task(id: ObjectIdentifier(shown)) {
                #if DEBUG
                // For a TV simulator, which has no remote to press the button with.
                if sample == nil, ProcessInfo.processInfo.environment["MIRU_DEV_LOOK"] != nil { return start() }
                #endif
                await shown.start()
            }
            // The podcast key goes to the family's other devices once there is a family.
            .onChange(of: HubCloud.shared.family?.id, initial: true) { PodcastKeys.share() }
            // "Sign out of Plex" in the made-up settings leaves too.
            .onChange(of: isSignedOut) { _, out in if out, sample != nil { end() } }
            .preferredColorScheme(.dark)
    }

    private var isSignedOut: Bool { if case .signedOut = sample?.phase { true } else { false } }

    private func start() {
        guard sample == nil else { return }
        sample = Sample.start()
    }

    private func end() {
        guard sample != nil else { return }
        sample?.session?.retire()
        // Before the real app's screens start, so they never read anything made up.
        Sample.end()
        sample = nil
    }
}
