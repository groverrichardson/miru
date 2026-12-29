import SwiftUI

/// What a locked tab shows on the TV. The list itself is on the kid's iPad.
struct TVHubLocked: View {
    let lock: HubPlan.Lock
    private var detail: String { lock == .stage1 || lock == .stage2 ? "Your list is on your iPad." : lock.detail }

    var body: some View {
        VStack(spacing: 34) {
            // The same pictures as on the iPad.
            Image(systemName: lock.isTime ? "moon.stars.fill" : "lock.fill").font(.system(size: 150)).foregroundStyle(Color.sunshine).accessibilityHidden(true)
            Text(lock.title).font(.kid(64)).foregroundStyle(.white).multilineTextAlignment(.center)
            Text(detail)
                .font(.kid(36, .semibold)).foregroundStyle(.white.opacity(0.7))
            // Something to land on, so the remote doesn't get stuck.
            TVPill(symbol: "speaker.wave.2.fill", label: "Read it to me", color: .skyBlue) { Speaker.shared.say(lock.title + " " + detail) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
