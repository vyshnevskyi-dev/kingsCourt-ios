import UIKit
import UserNotifications

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        if ProcessInfo.processInfo.arguments.contains("-screenshot-mode") {
            return true
        }

        UNUserNotificationCenter.current().delegate = self

        application.registerForRemoteNotifications()

        Task { @MainActor in
            let settings = ConcreteLeagueAppSettings.create()
                .serverURL("https://concrete-league-rain-beat-time-home.online")
                .hasATT(false)
                .build()
            await ConcreteLeagueAppRouter.shared.start(settings: settings)
        }
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = ConcreteLeagueAppRouter.tokenString(from: deviceToken)
        ConcreteLeagueAppLogger.log("APNs token received: \(token.prefix(20))...")
        ConcreteLeagueAppRouter.shared.updatePushToken(token)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        ConcreteLeagueAppLogger.error("APNs registration failed", error)
    }

    // MARK: - Push Notification Deep Link

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        ConcreteLeagueAppLogger.log("Push tapped: \(userInfo)")

        if let urlString = userInfo["url"] as? String,
           let url = URL(string: urlString) {
            ConcreteLeagueAppLogger.log("Opening push deep link: \(urlString)")
            UIApplication.shared.open(url)
        }
        completionHandler()
    }

    // Show push banner even when app is in foreground
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .badge])
    }
}
