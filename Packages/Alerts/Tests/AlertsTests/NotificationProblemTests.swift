import Testing

@testable import Alerts

@Suite struct NotificationProblemTests {
    private func permission(
        _ authorization: NotificationPermission.Authorization, alerts: NotificationPermission.Setting = .enabled,
        timeSensitive: NotificationPermission.Setting = .enabled
    ) -> NotificationPermission {
        NotificationPermission(authorization: authorization, alerts: alerts, timeSensitive: timeSensitive)
    }

    @Test func itNamesWhatIsOff() {
        #expect(NotificationProblem(permission(.denied)) == .off)
        #expect(NotificationProblem(permission(.authorized, alerts: .disabled)) == .off)
        #expect(NotificationProblem(permission(.provisional)) == .silent)
        #expect(NotificationProblem(permission(.authorized, timeSensitive: .disabled)) == .timeSensitiveOff)
    }

    /// The same condition as the banner: no problem is named while the banner wouldn't show.
    @Test func nothingIsNamedWhileNothingIsOff() {
        #expect(NotificationProblem(.notDetermined) == nil)
        #expect(NotificationProblem(permission(.authorized)) == nil)
        #expect(NotificationProblem(permission(.authorized, timeSensitive: .notSupported)) == nil)
    }

    @Test func aPumpWithNoScreenIsToldAboutItsOwnAlerts() {
        #expect(NotificationProblem.off.body(phoneIsDisplay: true).contains("Your pump's alerts"))
        #expect(!NotificationProblem.off.body(phoneIsDisplay: false).contains("Your pump's alerts"))
    }
}
