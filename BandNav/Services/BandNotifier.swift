import Foundation
import UserNotifications

@MainActor
final class BandNotifier {
    static let shared = BandNotifier()

    private var sentIdentifiers: [String] = []

    private init() {}

    func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    func sendNavigationAlert(title: String, body: String, delaySeconds: TimeInterval = 0) {
        let center = UNUserNotificationCenter.current()

        // Remove previous BandNav alerts from iPhone Notification Center to prevent clutter,
        // while still assigning a fresh identifier so Mi Band 8 reliably vibrates on every turn.
        if !sentIdentifiers.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: sentIdentifiers)
            center.removePendingNotificationRequests(withIdentifiers: sentIdentifiers)
            sentIdentifiers.removeAll()
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }

        let trigger: UNNotificationTrigger?
        if delaySeconds > 0 {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: delaySeconds, repeats: false)
        } else {
            trigger = nil
        }

        let id = "bandnav.turn.\(UUID().uuidString)"
        sentIdentifiers.append(id)

        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        center.add(request) { _ in }
    }

    func sendScheduledDemoAlert(title: String, body: String, delaySeconds: TimeInterval) {
        let center = UNUserNotificationCenter.current()

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(0.5, delaySeconds), repeats: false)
        let id = "bandnav.demo.\(UUID().uuidString)"
        sentIdentifiers.append(id)

        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        center.add(request) { _ in }
    }

    func sendTestNotification(delaySeconds: TimeInterval = 5) {
        let formatted = BandFormatter.formatNotification(
            maneuver: .turnRight,
            distanceToTurnMeters: 50,
            streetName: "Đường Nguyễn Huệ",
            remainingDistanceMeters: 2300,
            remainingSeconds: 360
        )
        sendNavigationAlert(title: formatted.title, body: formatted.body, delaySeconds: delaySeconds)
    }

    func clearAllAlerts() {
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
        sentIdentifiers.removeAll()
    }
}
