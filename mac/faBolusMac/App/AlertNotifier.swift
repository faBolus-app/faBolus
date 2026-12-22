import Observation
import RemoteProtocol
import UserNotifications

/// The Mac's own notifications for the phone's alerts. A mirror: the phone stays the alarm, and one here goes once the
/// phone no longer lists its alert. A click opens the alert in the panel, where it can be answered; nothing is
/// answered from the notification itself, so one clicked away by habit changes nothing.
@Observable @MainActor
final class AlertNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// The user, or a profile on this Mac, doesn't let the app notify.
    private(set) var isBlocked = false
    @ObservationIgnored var opened: @MainActor () -> Void = {}
    private var center: UNUserNotificationCenter { .current() }
    @ObservationIgnored private var posted: Set<String> = []

    func start() {
        center.delegate = self
        // Ones left from an earlier run may be long over; the phone's next status posts what still stands.
        withdrawAll()
    }

    /// Asks macOS, which asks the user the first time only, and notes the answer.
    func ask() { Task { _ = await allowed() } }

    private func allowed() async -> Bool {
        let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
        isBlocked = !allowed
        return allowed
    }

    func post(_ alerts: [AlertItem]) {
        for alert in alerts { posted.insert(alert.id) }
        Task {
            guard await allowed() else { return }
            for alert in alerts where posted.contains(alert.id) {
                let content = UNMutableNotificationContent()
                content.title = alert.title
                content.body = alert.body
                content.sound = .default
                try? await center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
            }
        }
    }

    func keepOnly(_ ids: Set<String>) {
        let gone = posted.subtracting(ids)
        guard !gone.isEmpty else { return }
        posted.subtract(gone)
        center.removeDeliveredNotifications(withIdentifiers: Array(gone))
    }

    func withdrawAll() {
        posted = []
        center.removeAllDeliveredNotifications()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async { await opened() }
}
