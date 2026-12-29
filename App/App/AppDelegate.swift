import UIKit
import UserNotifications

/// Lets the system wake the app to finish downloads that ran while it was closed.
final class MarqueeAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // For the kids' hub: another family device changed something.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await HubCloud.shared.start()
        // A day off marked on a phone has to reach this iPad's alarms even while Miru is closed.
        await HubAlarms.shared.schedule()
        // More time from a parent opens games again while Miru is closed.
        ScreenClock.shared.hubChanged()
        await ChoreClock.shared.remind()
        return .newData
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // The timer on the screen shows it better.
        let mine = notification.request.identifier == ChoreClock.reminderID || notification.request.trigger is UNPushNotificationTrigger
        let showing = await ChoreClock.shared.showing
        return mine && showing ? [] : [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.trigger is UNPushNotificationTrigger else { return }
        // On a kid's iPad it's about their timer, which shows by itself.
        await MainActor.run { if HubCloud.shared.kid == nil { HubStore.shared.opensHub = true } }
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == DownloadCenter.sessionID else { return completionHandler() }
        MainActor.assumeIsolated { DownloadCenter.shared.backgroundCompletion = completionHandler }
    }
}
