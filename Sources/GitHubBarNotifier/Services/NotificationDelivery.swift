import Foundation
import UserNotifications
import AppKit

final class NotificationDelivery: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()

    /// Called with the GitHub thread ID when the user clicks a delivered banner.
    var onOpen: ((String) -> Void)?

    override init() {
        super.init()
        center.delegate = self
    }

    func requestAuthorization() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    func deliver(_ notification: GitHubNotification) {
        let content = UNMutableNotificationContent()
        content.title = notification.repository.fullName
        content.body = notification.subject.title
        content.sound = .default
        var info: [String: Any] = ["threadID": notification.id]
        if let url = notification.webURL {
            info["url"] = url.absoluteString
        }
        content.userInfo = info
        // Unique per event (thread + updatedAt) so a new update shows its own
        // banner instead of coalescing with / replacing the thread's prior one.
        let request = UNNotificationRequest(identifier: notification.deliveryEventID,
                                            content: content, trigger: nil)
        center.add(request, withCompletionHandler: nil)
    }

    // Present banners even while the menu bar app is "foreground".
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        if let urlString = response.notification.request.content.userInfo["url"] as? String,
           let url = URL(string: urlString) {
            _ = await MainActor.run { NSWorkspace.shared.open(url) }
        }
        // The request identifier now encodes the *event* (thread id + updatedAt),
        // so the bare thread id is carried explicitly in userInfo for mark-read.
        let threadID = (response.notification.request.content.userInfo["threadID"] as? String)
            ?? response.notification.request.identifier
        await MainActor.run { onOpen?(threadID) }
    }
}
