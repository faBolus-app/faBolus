// `AlertInterruptionLevel` is adapted from LoopKit's Alert.InterruptionLevel (LoopKit/LoopKit `a5beee96`,
// LoopKit/Alert.swift), Copyright © 2020 LoopKit Authors, MIT License.

import Foundation

/// How hard a notification interrupts. The cases and their meanings are iOS's own
/// `UNNotificationInterruptionLevel`; the type is the app's so nothing above the notification layer imports
/// UserNotifications. The interruption level is in the alert model, as LoopKit's `Alert.InterruptionLevel` is.
public enum AlertInterruptionLevel: Int, Sendable, Hashable, Codable, CaseIterable, Comparable {
    /// Added to Notification Center without lighting the screen or playing a sound.
    case passive = 0
    /// Shown at once, lights the screen, may play a sound. Focus and Do Not Disturb can hold it.
    case active = 1
    /// Shown at once, and may be shown during Focus and Do Not Disturb.
    case timeSensitive = 2
    /// Always shown and sounds through the mute switch. Needs Apple's Critical Alerts entitlement.
    case critical = 3

    public static func < (a: AlertInterruptionLevel, b: AlertInterruptionLevel) -> Bool { a.rawValue < b.rawValue }

    /// The loudest level the alert policy gives a notification. Only an alarm sounded as a Critical Alert
    /// (`AlarmChannel.criticalAlert`) goes above it, and only in a build that has Apple's entitlement.
    public static let releaseCeiling: AlertInterruptionLevel = .timeSensitive
}

/// A way an alarm sounds past its notification, strongest first. An alarm uses the first one iOS allows and
/// the user hasn't turned off; with none, its notification repeats, time-sensitive, until acknowledged.
public enum AlarmChannel: String, Sendable, Hashable, Codable, CaseIterable {
    /// The notification itself, as a Critical Alert: it sounds through the mute switch and Focus. Needs Apple's
    /// entitlement in the build and the user's permission.
    case criticalAlert
    /// An iOS alarm (AlarmKit, iOS 26 and later): it rings through the mute switch and Focus until stopped.
    /// Needs the user's permission.
    case alarm
    /// A sound the app plays itself, through the mute switch. Only while iOS lets the app run.
    case sound

    /// The settings label.
    public var label: String {
        switch self {
        case .criticalAlert: return "Critical Alerts"
        case .alarm: return "Alarms"
        case .sound: return "Sound in the app"
        }
    }
}

/// Which alarm channels iOS allows right now, read from the notification settings, AlarmKit and the device.
public struct AlarmAvailability: Sendable, Hashable, Codable {
    /// The build has the Critical Alerts entitlement and the user allowed Critical Alerts.
    public var criticalAlerts: Bool
    /// AlarmKit is there (iOS 26 and later) and the user allowed alarms.
    public var alarms: Bool
    /// The app can play a sound itself (a phone; never a test host).
    public var sound: Bool

    public init(criticalAlerts: Bool = false, alarms: Bool = false, sound: Bool = false) {
        self.criticalAlerts = criticalAlerts
        self.alarms = alarms
        self.sound = sound
    }

    /// Nothing but notifications.
    public static let none = AlarmAvailability()

    public func allows(_ channel: AlarmChannel) -> Bool {
        switch channel {
        case .criticalAlert: return criticalAlerts
        case .alarm: return alarms
        case .sound: return sound
        }
    }
}

/// The alert policy core: which categories exist, how loud each one is (fixed per category), and
/// whether a candidate notification is posted. Pure: no clock, no I/O, no settings read from anywhere
/// but the `AlertPolicy` passed in.
public enum NotificationBroker {

    /// The categories the user sees in settings, each on or off. Urgency is fixed per category.
    public enum Category: String, CaseIterable, Sendable, Codable {
        /// A bolus whose outcome the app lost track of, and later how it settled. Never off: the user is
        /// always told right away when an outcome is unknown, and again when pump history settles it.
        case bolusReconciliation
        /// The pump hasn't been reachable for the delay the user chose.
        case pumpDisconnect
        /// The link keeps dropping before it holds.
        case pumpConnectionUnstable
        /// The backup CGM reads urgently low while the pump's own CGM feed is unavailable.
        case urgentLowGlucose
        /// No fresh glucose from any source. Shown in the app only; never a notification this release.
        case cgmDataLoss
        /// A pump alert, alarm, malfunction or reminder, mirrored from the pump.
        case pumpAlert
        /// A CGM alert or error, mirrored from the pump.
        case pumpCgmAlert
        /// A bolus the pump refused, or that the app knows didn't deliver.
        case bolusDeliveryFailed
        /// A remote's bolus request that the phone refused before it reached the pump.
        case remoteBolusRejected
        /// What the bedtime check found likely to alert overnight. Off unless the user turns a trigger on.
        case bedtimeCheck
        /// Glucose rose as if a meal was eaten without a bolus (Loop's missed meal detection). Advisory and
        /// off until the user turns it on.
        case missedMeal
        /// faBolus set the pump's clock to the phone's, and by how much it moved.
        case pumpClock
        /// faBolus couldn't do what a Focus or a Shortcut asked of Control-IQ's Exercise or Sleep. Only failures:
        /// what went as asked is in the logbook alone. Only for a pump whose activities are switched from the
        /// phone. The name predates Shortcuts and is kept: it is stored with the
        /// alert settings.
        case controlIQFocus
        /// The phone can't send to the Garmin watch until the app is opened again (`WatchLinkState.sendsStuck`).
        case watchStuck

        /// The fixed interruption level. The app's own safety alerts are time-sensitive: the pump knows
        /// nothing about the phone's link, the backup CGM or the app's dose ledger, so the app is their
        /// only annunciator. What the pump already annunciates itself is posted at the standard level.
        public var level: AlertInterruptionLevel {
            switch self {
            case .bolusReconciliation, .pumpDisconnect, .pumpConnectionUnstable, .urgentLowGlucose, .cgmDataLoss:
                return .timeSensitive
            // It comes as a Focus (Sleep, often) turns on, which holds an active notification until morning.
            // Time-sensitive comes through when the Focus allows time-sensitive notifications or faBolus.
            case .bedtimeCheck:
                return .timeSensitive
            // A missed meal is posted at Loop's level: a standard notification with sound, not past Focus.
            case .pumpAlert, .pumpCgmAlert, .bolusDeliveryFailed, .remoteBolusRejected, .missedMeal, .pumpClock,
                .controlIQFocus, .watchStuck:
                return .active
            }
        }

        /// How hard the category would push past the first notification for a message of `severity`, before
        /// the pump's ceiling, the user's settings and iOS lower it. A pump with its own screen sounds its own
        /// alarms, so its ceiling (`PumpCapabilities.maxAlertEscalation`) is `.none` and nothing here applies;
        /// a pump without one relies on the phone to keep sounding until someone acknowledges.
        ///
        /// What stops or threatens delivery (a pump alarm or malfunction) and an urgent low sound as alarms;
        /// a pump or CGM alert, and a bolus whose outcome is unknown, repeat until acknowledged; a reminder
        /// and everything else notifies once. A CGM alert the pump mirrors repeats, whatever its severity: the
        /// app's own urgent low is the alarm for glucose.
        public func escalation(for severity: AlertSeverity) -> AlertEscalation {
            switch self {
            case .urgentLowGlucose:
                return .critical
            case .pumpAlert:
                switch severity {
                case .critical: return .critical
                case .warning: return .repeat
                case .info: return .none
                }
            case .pumpCgmAlert:
                return severity == .info ? .none : .repeat
            case .bolusReconciliation:
                return .repeat
            case .pumpDisconnect, .pumpConnectionUnstable, .cgmDataLoss, .bolusDeliveryFailed, .remoteBolusRejected,
                .bedtimeCheck, .missedMeal, .pumpClock, .controlIQFocus, .watchStuck:
                return .none
            }
        }

        /// The most any message in this category asks for: how far its repeat setting goes.
        public var maxEscalation: AlertEscalation {
            AlertSeverity.allCases.map(escalation(for:)).max() ?? .none
        }

        /// Whether a message in this category ever repeats or sounds an alarm, for some pump: the categories
        /// settings offers a repeat setting for.
        public var canEscalate: Bool { maxEscalation > .none }

        /// The app's own safety categories, posted time-sensitive. The bedtime check is posted time-sensitive
        /// too, but it is advice the user asked for, not a safety alert.
        public var isSafetySet: Bool { level >= .timeSensitive && self != .bedtimeCheck }

        /// Every category but the bolus result can be turned off, on its own or with all of faBolus's alerts.
        public var canBeTurnedOff: Bool { self != .bolusReconciliation }

        /// A pump alert the user can clear only from the phone, because the pump has no screen of its own (a `ceiling`
        /// above `.none`). No setting stops one from coming: hidden, it couldn't be cleared.
        public func mustBeCleared(ceiling: AlertEscalation) -> Bool {
            ceiling > .none && (self == .pumpAlert || self == .pumpCgmAlert)
        }

        /// Whether the category ever becomes a notification. CGM loss is shown in the app only: the old app
        /// notified once per advanced reading. It keeps a category and a level so a pump without its own screen
        /// can make it an alert later.
        public var deliversAsNotification: Bool { self != .cgmDataLoss }

        /// The settings label.
        public var label: String {
            switch self {
            case .bolusReconciliation: return "Bolus result"
            case .pumpDisconnect: return "Pump disconnected"
            case .pumpConnectionUnstable: return "Connection unstable"
            case .urgentLowGlucose: return "Backup CGM urgent low"
            case .cgmDataLoss: return "CGM loss"
            case .pumpAlert: return "Pump problems & reminders"
            case .pumpCgmAlert: return "Pump’s glucose & sensor alerts"
            case .bolusDeliveryFailed: return "Bolus not delivered"
            case .remoteBolusRejected: return "Remote bolus refused"
            case .bedtimeCheck: return "Bedtime check"
            case .missedMeal: return "Possible missed meal"
            case .pumpClock: return "Pump clock set"
            case .controlIQFocus: return "Focus and Shortcut problems"
            case .watchStuck: return "Watch updates stopped"
            }
        }
    }

    // MARK: - Message

    /// A candidate notification. `identifier` is the notification's own identity: posting again under the
    /// same identifier replaces it, and withdrawing it removes it.
    public struct Message: Sendable, Hashable, Codable {
        public var category: Category
        public var severity: AlertSeverity
        public var title: String
        public var body: String
        public var identifier: String
        public init(category: Category, severity: AlertSeverity, title: String, body: String, identifier: String) {
            self.category = category
            self.severity = severity
            self.title = title
            self.body = body
            self.identifier = identifier
        }
    }

    // MARK: - Decision

    public enum SuppressionReason: String, Sendable, Hashable {
        /// The user turned all of faBolus's alerts off. Never the reason for the bolus result.
        case allAlertsOff
        /// The user turned the category off.
        case categoryOff
        /// The category is shown in the app only and never notifies.
        case uiStateOnly
    }

    public struct Decision: Sendable, Hashable {
        /// The level to post at, or `nil` when the message isn't posted.
        public let level: AlertInterruptionLevel?
        /// How hard to push past the first notification, when posted.
        public let escalation: AlertEscalation?
        /// How an alarm (`escalation == .critical`) sounds; `nil` for anything less, and for an alarm with no
        /// channel allowed, whose notification repeats instead.
        public let channel: AlarmChannel?
        public let reason: SuppressionReason?
        public var deliver: Bool { level != nil }

        init(
            level: AlertInterruptionLevel?, escalation: AlertEscalation?, channel: AlarmChannel? = nil,
            reason: SuppressionReason?
        ) {
            self.level = level
            self.escalation = escalation
            self.channel = channel
            self.reason = reason
        }
    }

    /// Whether `message` is posted, and how. Its category and severity count: see `decide(_:severity:...)`.
    public static func decide(
        _ message: Message, policy: AlertPolicy, quiet: Bool = false, ceiling: AlertEscalation = .none,
        availability: AlarmAvailability = .none
    ) -> Decision {
        decide(
            message.category, severity: message.severity, policy: policy, quiet: quiet, ceiling: ceiling,
            availability: availability)
    }

    /// Whether a notification in `category` is posted, and how. A category that notifies and is on is
    /// posted at its fixed level. Nothing else suppresses it: no count, snooze or rate limit. Nothing
    /// silences the bolus result, not even turning all of faBolus's alerts off: it answers the user's own
    /// dose, and no other app can tell them how it ended.
    ///
    /// How hard it pushes past the first notification is the lowest of four: what the category asks for a
    /// message of `severity`, the pump's `ceiling` (`PumpCapabilities.maxAlertEscalation`, `.none` for a pump
    /// with its own screen), the user's setting for the category, and what iOS allows (`availability` and
    /// the channels the user left on): an alarm needs a channel to sound on, and without one it repeats
    /// as a notification.
    ///
    /// A pump alert that can only be cleared from the phone is posted whatever the switches say
    /// (`Category.mustBeCleared`). Any other glucose or sensor alert of the pump's follows its own switch, `alert`,
    /// and each follows its own choice while quiet.
    ///
    /// While faBolus's quiet mode is on (`quiet`), a category the user hasn't let alert while quiet is posted
    /// passive: to the list without lighting the screen or sounding, and the watch doesn't vibrate. It is
    /// still posted, never dropped, and it doesn't repeat; the bolus result always alerts, and so does an
    /// alarm.
    public static func decide(
        _ category: Category, severity: AlertSeverity = .warning, policy: AlertPolicy, quiet: Bool = false,
        ceiling: AlertEscalation = .none, availability: AlarmAvailability = .none, alert: PumpAlertSwitch? = nil
    ) -> Decision {
        if !category.deliversAsNotification { return Decision(level: nil, escalation: nil, reason: .uiStateOnly) }
        let mustCome = category.mustBeCleared(ceiling: ceiling)
        if policy.allAlertsOff && category.canBeTurnedOff && !mustCome {
            return Decision(level: nil, escalation: nil, reason: .allAlertsOff)
        }
        if !mustCome, !(alert.map(policy.isOn) ?? policy.isOn(category)) {
            return Decision(level: nil, escalation: nil, reason: .categoryOff)
        }
        let channel = alarmChannel(availability: availability, policy: policy)
        let iosAllows: AlertEscalation = channel == nil ? .repeat : .critical
        let escalation =
            [category.escalation(for: severity), ceiling, policy.escalationLimit(for: category), iosAllows].min()
            ?? AlertEscalation.none
        // Quiet mode follows a Focus such as Sleep, and a pump without a screen has nothing else to wake the
        // user for an occlusion: what would sound as an alarm still does. Lowering the kind to Repeat or Once
        // lets quiet mode take it.
        if quiet && !(alert.map(policy.alertsWhileQuiet) ?? policy.alertsWhileQuiet(category)) && escalation < .critical
        {
            return Decision(level: .passive, escalation: AlertEscalation.none, reason: nil)
        }
        // What repeats is what nothing else annunciates, so it comes through a Focus that allows
        // time-sensitive notifications, like the app's own safety alerts.
        let level =
            escalation >= .repeat
            ? AlertInterruptionLevel.releaseCeiling : Swift.min(category.level, AlertInterruptionLevel.releaseCeiling)
        return Decision(
            level: level, escalation: escalation, channel: escalation == .critical ? channel : nil, reason: nil)
    }

    /// The strongest channel iOS allows that the user left on, or `nil` when there is none.
    public static func alarmChannel(availability: AlarmAvailability, policy: AlertPolicy) -> AlarmChannel? {
        AlarmChannel.allCases.first { availability.allows($0) && policy.isChannelOn($0) }
    }
}
