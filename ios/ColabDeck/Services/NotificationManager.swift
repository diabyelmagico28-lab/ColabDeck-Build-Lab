import Foundation
import UserNotifications
import UIKit

final class DeckPushDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var device: String?
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken data: Data) {
        Self.device = data.map { String(format: "%02x", $0) }.joined()
        NotificationCenter.default.post(name: .deckPushChanged, object: nil)
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NotificationCenter.default.post(name: .deckPushChanged, object: nil)
    }
}

extension Notification.Name {
    static let deckPushChanged = Notification.Name("deck.push.changed")
}

@MainActor
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var isAuthorized: Bool = false

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func refreshStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        isAuthorized = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
    }

    func requestIfNotDetermined() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            await requestAuthorization()
        } else {
            isAuthorized = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
        }
    }

    func requestAuthorization() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            isAuthorized = granted
        } catch {
            isAuthorized = false
        }
    }

    func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false)
        let request = UNNotificationRequest(
            identifier: "colabdeck-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        let info = response.notification.request.content.userInfo
        guard let id = info["run"] as? String, let workspace = info["workspace"] as? String,
              id.range(of: #"^agent_[0-9a-f]{10}$"#, options: .regularExpression) != nil,
              workspace.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil,
              let data = try? JSONEncoder().encode(AgentRunHandoff(runID: id, workspaceID: workspace, host: "")),
              let value = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(value, forKey: AgentRunHandoff.storageKey)
        UserDefaults.standard.set(true, forKey: "deck.openPush")
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
