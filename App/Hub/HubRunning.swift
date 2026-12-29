import SwiftUI

extension View {
    /// Keeps the kids' hub going for the whole app: syncing, alarms and the family code link.
    func hubRunning(model: AppModel) -> some View { modifier(HubRunning(model: model)) }
}

private struct HubRunning: ViewModifier {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var joining: JoinCode?

    private struct JoinCode: Identifiable { let id: String }

    func body(content: Content) -> some View {
        content
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                HubRulesBridge.shared.start(rules: model.rules)
                await HubCloud.shared.start()
                HubStore.shared.plantStoryLists(StorySeed.all)
                await HubAlarms.shared.schedule()
                await HubNudge.plan()
            }
            .task(id: scenePhase == .active) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    HubAlarms.shared.tick()
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            // Straight over the Wi-Fi, as long as Miru is in front.
            .onChange(of: scenePhase == .active, initial: true) { _, inFront in
                HubCloud.shared.near(inFront)
                if inFront { RemoteClient.shared.bringWhatsOwed() }
            }
            // A kid's own settings count the moment they're here.
            .onChange(of: HubStore.shared.changes) { HubRulesBridge.shared.bothWays() }
            // Anything new (a day off, a different time) can move the alarms. Wait for a pause first.
            .task(id: HubStore.shared.changes) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                HubRulesBridge.shared.bothWays()
                ScreenClock.shared.hubChanged()
                await HubAlarms.shared.schedule()
            }
            .onChange(of: model.users) { HubStore.shared.setKids(from: model) }
            .onOpenURL { url in
                guard url.scheme == Edition.scheme, url.host == "family",
                      let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else { return }
                HubStore.shared.setKids(from: model)
                joining = JoinCode(id: code)
            }
            .fullScreenCover(item: $joining) { HubJoinView(code: $0.id) }
    }
}
