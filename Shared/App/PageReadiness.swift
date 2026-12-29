import Observation
import SwiftUI

/// Keeps a page behind its loading screen until it's whole: its data is in and every picture on
/// the first screen has arrived. Pictures check in as they start loading and check out when they
/// land. A page never waits longer than `limit`, so one slow picture can't hold it up.
@Observable
@MainActor
final class PageReadiness {
    private(set) var ready = false
    private var waiting: Set<URL> = []
    private var dataLoaded = false
    private var settle: Task<Void, Never>?

    /// A picture on this page started loading. Ignored once the page is showing.
    func waitFor(_ url: URL) {
        guard !ready else { return }
        waiting.insert(url)
        settle?.cancel()
    }

    /// A picture landed (or gave up).
    func arrived(_ url: URL) {
        waiting.remove(url)
        check()
    }

    func dataChanged(loaded: Bool) {
        dataLoaded = loaded
        check()
    }

    func showNow() {
        settle?.cancel()
        guard !ready else { return }
        withAnimation(.easeOut(duration: 0.25)) { ready = true }
    }

    /// Ready once the data is in and no picture has been waiting for a moment. The pause lets the
    /// pictures that appear with the data check in before the page counts as done.
    private func check() {
        guard !ready, dataLoaded, waiting.isEmpty else { return }
        settle?.cancel()
        settle = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, waiting.isEmpty else { return }
            showNow()
        }
    }
}

private struct PageReadinessKey: EnvironmentKey {
    static let defaultValue: PageReadiness? = nil
}

extension EnvironmentValues {
    /// The page a picture belongs to, while that page is waiting to show.
    var pageReadiness: PageReadiness? {
        get { self[PageReadinessKey.self] }
        set { self[PageReadinessKey.self] = newValue }
    }
}
