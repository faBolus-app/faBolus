// The notification-center protocol, the request built from an alert and the paired pending/delivered removal
// are adapted from Loop's UserNotificationAlertScheduler (LoopKit/Loop `5465bcd`,
// Loop/Managers/Alerts/UserNotificationAlertScheduler.swift), Copyright © 2020 LoopKit Authors, MIT License.

import Foundation
import faBolusCore

#if canImport(UserNotifications)
import UserNotifications
#endif

/// The OS side of the alert pipeline, as narrow as the coordinator needs, so tests run without a
/// notification center (LoopKit's `UserNotificationCenter` protocol has the same shape).
public protocol NotificationScheduling: Sendable {
    /// Add `request`, replacing any request with its identifier. A request whose fire date has passed
    /// fires at once.
    func add(_ request: AlertRequest, now: Date) async throws
    /// Remove these identifiers, pending and delivered.
    func remove(identifiers: [String]) async
    /// Remove every notification the app has, pending and delivered.
    func removeAll() async
    /// The current notification settings, with the alarm channels iOS allows.
    func permission() async -> NotificationPermission
    /// Ask iOS to let the app sound alarms (AlarmKit), if it hasn't been asked.
    func requestAlarmAuthorization() async
}

extension NotificationScheduling {
    public func requestAlarmAuthorization() async {}
}

/// The notification categories and actions, by name, shared by the registration and the response handler.
public enum AlertNotificationCategories {
    /// A dismissable pump notification: it carries "Clear", which dismisses it on the pump.
    public static let dismissablePumpAlert = "PUMP_ALERT"
    public static let clearAction = "CLEAR"
    /// The missed-meal notice: "Bolus" opens the bolus screen, "Dismiss" (or a swipe) addresses it. Neither
    /// doses; addressing it on the phone withdraws it from the watch too.
    public static let missedMealBolusAction = "MISSED_MEAL_BOLUS"
    public static let missedMealDismissAction = "MISSED_MEAL_DISMISS"
    /// The userInfo keys every request carries.
    public static let categoryKey = "alertCategory"
    public static let pumpAlertKey = "pumpAlert"
    /// Carried by a request that repeats until acknowledged, and by the alert it repeats: the alert any
    /// response to the notification acknowledges.
    public static let acknowledgeKey = "acknowledges"

    /// The notification category identifier for `request`. Only a pump notification the phone may clear (its
    /// `remoteClear`, the session's one decision) has an action; nothing has a snooze, and the bolus result
    /// has no action at all, so nothing silences it.
    public static func identifier(for request: AlertRequest) -> String {
        if let alert = request.pumpAlert, alert.remoteClear != .unavailable, !alert.isMalfunction {
            return dismissablePumpAlert
        }
        return request.category.rawValue
    }

    /// How the user answered a missed-meal notice, if this response is one: "Bolus" or a tap on the notice opens
    /// the bolus screen (Loop's tap opens its carb entry); "Dismiss" or a swipe sets it aside. Either addresses
    /// it on the phone and the watch.
    public enum MissedMealResponse: Equatable, Sendable { case bolus, dismiss }

    public static func missedMealResponse(actionIdentifier: String, categoryIdentifier: String) -> MissedMealResponse? {
        guard categoryIdentifier == NotificationBroker.Category.missedMeal.rawValue else { return nil }
        switch actionIdentifier {
        case missedMealBolusAction, defaultActionIdentifier: return .bolus
        case missedMealDismissAction, dismissActionIdentifier: return .dismiss
        default: return nil
        }
    }

    /// iOS's identifiers for a tap on the notice and a swipe-away, as plain strings so this reads off-device.
    public static let defaultActionIdentifier = "com.apple.UNNotificationDefaultActionIdentifier"
    public static let dismissActionIdentifier = "com.apple.UNNotificationDismissActionIdentifier"

    /// The pump notification to dismiss for a notification response, when the user tapped "Clear".
    public static func pumpAlertToClear(actionIdentifier: String, userInfo: [AnyHashable: Any]) -> PumpAlert? {
        guard actionIdentifier == clearAction, let json = userInfo[pumpAlertKey] as? String,
            let data = json.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(PumpAlert.self, from: data)
    }

    /// The alert a response to a notification acknowledges: any response (a tap, a swipe-away, an action) to
    /// one that repeats until acknowledged. A response to anything else acknowledges nothing.
    public static func alertToAcknowledge(userInfo: [AnyHashable: Any]) -> String? {
        userInfo[acknowledgeKey] as? String
    }

    /// The userInfo for `request`: its category, the pump notification it mirrors as JSON, and for an alert
    /// that repeats, the alert to acknowledge.
    public static func userInfo(for request: AlertRequest) -> [String: String] {
        var info = [categoryKey: request.category.rawValue]
        if request.escalation >= .repeat { info[acknowledgeKey] = request.repeatsFor ?? request.identifier }
        if let alert = request.pumpAlert, let data = try? JSONEncoder().encode(alert),
            let json = String(data: data, encoding: .utf8)
        {
            info[pumpAlertKey] = json
        }
        return info
    }
}

#if canImport(UserNotifications)
extension AlertInterruptionLevel {
    /// iOS's level for this one.
    public var userNotificationLevel: UNNotificationInterruptionLevel {
        switch self {
        case .passive: return .passive
        case .active: return .active
        case .timeSensitive: return .timeSensitive
        case .critical: return .critical
        }
    }
}

extension AlertNotificationCategories {
    /// Every category the app posts under, for `setNotificationCategories` at launch. Each reports a
    /// swipe-away (`customDismissAction`) so a dismissal can be counted.
    public static func registered() -> Set<UNNotificationCategory> {
        let clear = UNNotificationAction(
            identifier: clearAction, title: "Clear", options: [.authenticationRequired])
        var categories: Set<UNNotificationCategory> = [
            UNNotificationCategory(
                identifier: dismissablePumpAlert, actions: [clear], intentIdentifiers: [],
                options: [.customDismissAction])
        ]
        // "Bolus" opens the app (the bolus screen needs it unlocked); "Dismiss" needs no app.
        let bolus = UNNotificationAction(
            identifier: missedMealBolusAction, title: "Bolus", options: [.foreground, .authenticationRequired])
        let dismiss = UNNotificationAction(identifier: missedMealDismissAction, title: "Dismiss", options: [])
        for category in NotificationBroker.Category.allCases {
            categories.insert(
                UNNotificationCategory(
                    identifier: category.rawValue, actions: category == .missedMeal ? [bolus, dismiss] : [],
                    intentIdentifiers: [], options: [.customDismissAction]))
        }
        return categories
    }

    /// The content for `request`, at its level, with its category and userInfo. An alarm sounded as a
    /// Critical Alert plays the alarm sound at full volume through the mute switch.
    public static func content(for request: AlertRequest) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = request.title
        // Every other notification is faBolus's own.
        if request.pumpAlert != nil { content.subtitle = "From your pump" }
        content.body = request.body
        content.interruptionLevel = request.presentedLevel.userNotificationLevel
        switch request.presentedLevel {
        case .passive: content.sound = nil
        case .critical:
            content.sound = .criticalSoundNamed(UNNotificationSoundName(AlarmSound.fileName), withAudioVolume: 1)
        case .active, .timeSensitive: content.sound = .default
        }
        content.categoryIdentifier = identifier(for: request)
        content.threadIdentifier = request.category.rawValue
        content.userInfo = userInfo(for: request)
        return content
    }

    /// The trigger for `request`: a repeat re-alerts every interval (iOS's least is a minute) from when it is
    /// added; anything else fires at its date.
    public static func trigger(for request: AlertRequest, now: Date) -> UNTimeIntervalNotificationTrigger? {
        if let interval = request.repeatInterval {
            return UNTimeIntervalNotificationTrigger(timeInterval: Swift.max(60, interval), repeats: true)
        }
        return trigger(fireDate: request.fireDate, now: now)
    }

    /// The trigger for a request fired at `fireDate`: none (at once) when it has passed or is under a
    /// second away, since a time-interval trigger needs a positive interval.
    public static func trigger(fireDate: Date?, now: Date) -> UNTimeIntervalNotificationTrigger? {
        guard let fireDate else { return nil }
        let interval = fireDate.timeIntervalSince(now)
        return interval >= 1 ? UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false) : nil
    }
}

/// `NotificationScheduling` on the real notification center.
public struct UserNotificationScheduler: NotificationScheduling {
    public init() {}

    private var center: UNUserNotificationCenter { .current() }

    public func add(_ request: AlertRequest, now: Date) async throws {
        try await center.add(
            UNNotificationRequest(
                identifier: request.identifier, content: AlertNotificationCategories.content(for: request),
                trigger: AlertNotificationCategories.trigger(for: request, now: now)))
    }

    public func remove(identifiers: [String]) async {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    public func removeAll() async {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    /// The notification settings. `criticalAlertSetting` reads "not supported" in a build without Apple's
    /// entitlement, so such a build never counts Critical Alerts as allowed.
    public func permission() async -> NotificationPermission {
        let settings = await center.notificationSettings()
        return NotificationPermission(
            authorization: Self.authorization(settings.authorizationStatus),
            alerts: Self.setting(settings.alertSetting), timeSensitive: Self.setting(settings.timeSensitiveSetting),
            criticalAlerts: Self.setting(settings.criticalAlertSetting))
    }

    static func authorization(_ status: UNAuthorizationStatus) -> NotificationPermission.Authorization {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .authorized: return .authorized
        case .provisional: return .provisional
        #if os(iOS)
        case .ephemeral: return .ephemeral
        #endif
        // An unknown status can't be trusted to show anything, so it counts as off.
        @unknown default: return .denied
        }
    }

    static func setting(_ setting: UNNotificationSetting) -> NotificationPermission.Setting {
        switch setting {
        case .notSupported: return .notSupported
        case .disabled: return .disabled
        case .enabled: return .enabled
        @unknown default: return .disabled
        }
    }
}
#endif
