import Foundation
import faBolusCore

/// What iOS lets the app do with notifications, read from `UNNotificationSettings`.
public struct NotificationPermission: Sendable, Hashable {
    public enum Authorization: Sendable, Hashable {
        case notDetermined, denied, authorized, provisional, ephemeral
    }
    /// One of iOS's per-app notification settings.
    public enum Setting: Sendable, Hashable {
        /// The app doesn't support it (time-sensitive without the entitlement reads this way).
        case notSupported
        case disabled
        case enabled
    }

    /// Whether faBolus may schedule iOS alarms (AlarmKit).
    public enum Alarms: Sendable, Hashable {
        /// This iOS has no AlarmKit (before iOS 26).
        case unavailable
        case notDetermined, denied, authorized
    }

    public var authorization: Authorization
    /// Banners, Lock Screen and Notification Center as a whole (`alertSetting`).
    public var alerts: Setting
    public var timeSensitive: Setting
    /// Critical Alerts: `.notSupported` in a build without Apple's entitlement (every self-build today).
    public var criticalAlerts: Setting
    public var alarms: Alarms
    /// The app can play a sound itself while it runs (on a phone, never on a test host).
    public var inAppSound: Bool

    public init(
        authorization: Authorization, alerts: Setting, timeSensitive: Setting, criticalAlerts: Setting = .notSupported,
        alarms: Alarms = .unavailable, inAppSound: Bool = false
    ) {
        self.authorization = authorization
        self.alerts = alerts
        self.timeSensitive = timeSensitive
        self.criticalAlerts = criticalAlerts
        self.alarms = alarms
        self.inAppSound = inAppSound
    }

    /// Not asked yet. Treated as allowed: the app asks at launch, and nothing in Settings can be turned on
    /// before it has.
    public static let notDetermined = NotificationPermission(
        authorization: .notDetermined, alerts: .notSupported, timeSensitive: .notSupported)

    /// The alarm channels these permissions allow. A Critical Alert is a notification, so it needs
    /// notifications allowed too; an iOS alarm and the app's own sound don't.
    public var alarmAvailability: AlarmAvailability {
        AlarmAvailability(
            criticalAlerts: criticalAlerts == .enabled && authorization == .authorized, alarms: alarms == .authorized,
            sound: inAppSound)
    }

    /// No channel can sound an alarm past a notification that Focus or the mute switch can silence, for the
    /// channels `policy` leaves on.
    public func noAudibleChannel(policy: AlertPolicy) -> Bool {
        NotificationBroker.alarmChannel(availability: alarmAvailability, policy: policy) == nil
    }

    /// The app's alerts can't reach the user: denied, quiet-only (provisional or ephemeral delivers to
    /// Notification Center without a banner or sound), alerts turned off, or time-sensitive turned off
    /// (which lets Focus hold the safety alerts). Without the Critical Alerts entitlement, these iOS
    /// settings can silence any alert, which is why the app also shows open bolus results in the app.
    public var isOff: Bool {
        switch authorization {
        case .notDetermined: return false
        case .denied, .provisional, .ephemeral: return true
        case .authorized: return alerts == .disabled || timeSensitive == .disabled
        }
    }
}

/// A persistent banner in the app. It stays while its condition holds and can't be dismissed.
public enum InAppBanner: Sendable, Hashable, CaseIterable {
    /// A bolus outcome is unknown and nobody has confirmed it on the pump. Shown whether or not
    /// notifications are allowed, because iOS settings can silence the notification.
    case unknownBolusOutcome
    /// The bolus ledger can't be read, so it may be hiding an unknown outcome. Shown whatever the
    /// notification settings, like an unknown outcome.
    case bolusRecordUnreadable
    /// The app's notifications can't reach the user.
    case notificationsOff

    public var title: String {
        switch self {
        case .unknownBolusOutcome, .bolusRecordUnreadable: return AlertEngine.unknownOutcomeTitle
        case .notificationsOff: return "Notifications are off"
        }
    }

    /// In the paired pump's words: a pump with no screen of its own can't be checked on the pump.
    public func body(_ wording: PumpWording = .ownScreen) -> String {
        switch self {
        case .unknownBolusOutcome:
            return BolusBlock.unknownOutcome(since: .distantPast).userMessage(wording)
        case .bolusRecordUnreadable:
            return BolusBlock.ledgerUnreadable.userMessage(wording)
        case .notificationsOff:
            // Owner-approved copy, 2026-11-01.
            return "faBolus can't alert you to bolus results, pump disconnects or urgent lows. Turn on "
                + "notifications for faBolus in Settings."
        }
    }

    /// Whether the banner offers a button that opens the app's page in iOS Settings.
    public var opensSettings: Bool { self == .notificationsOff }

    /// The banners to show, most important first.
    public static func current(
        openBolusResult: Bool, ledgerUnreadable: Bool, permission: NotificationPermission
    ) -> [InAppBanner] {
        var out: [InAppBanner] = []
        if openBolusResult { out.append(.unknownBolusOutcome) }
        if ledgerUnreadable { out.append(.bolusRecordUnreadable) }
        if permission.isOff { out.append(.notificationsOff) }
        return out
    }
}
