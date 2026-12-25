import Foundation

/// The user's alert settings: all of faBolus's alerts on or off, each category on or off, how far each may
/// repeat and how often, which alarm channels may sound, and how long the pump may be unreachable before
/// "Pump disconnected" notifies. Urgency isn't a setting; it is fixed per category.
///
/// Absent from a stored blob means on, so a fresh install, a category added later and a blob that
/// fails to decode all land on "on", never on silence. The advisory categories in `offByDefault` are the
/// exception: they notify only once the user turns them on, and land on "off" the same way.
public struct AlertPolicy: Sendable, Hashable, Codable {
    /// How long the pump may stay unreachable before "Pump disconnected" notifies. `never` turns the
    /// category off.
    public enum PumpDisconnectDelay: String, Sendable, Hashable, Codable, CaseIterable {
        case immediately, oneMinute, fiveMinutes, tenMinutes, fifteenMinutes, thirtyMinutes, never

        /// The delay in seconds, or `nil` for `never`.
        public var seconds: TimeInterval? {
            switch self {
            case .immediately: return 0
            case .oneMinute: return 60
            case .fiveMinutes: return 5 * 60
            case .tenMinutes: return 10 * 60
            case .fifteenMinutes: return 15 * 60
            case .thirtyMinutes: return 30 * 60
            case .never: return nil
            }
        }

        /// The default: quiet through brief drops.
        public static let standard: PumpDisconnectDelay = .fifteenMinutes
    }

    /// How often an alert that repeats until acknowledged comes again, or `never` for once.
    /// iOS repeats a notification no more often than once a minute, so every interval is above that.
    public enum RepeatInterval: String, Sendable, Hashable, Codable, CaseIterable {
        case twoMinutes, fiveMinutes, tenMinutes, thirtyMinutes, never

        /// The spacing in seconds, or `nil` for `never`: the alert comes once, an alarm rings once until
        /// stopped, and nothing brings back one left unacknowledged.
        public var seconds: TimeInterval? {
            switch self {
            case .twoMinutes: return 2 * 60
            case .fiveMinutes: return 5 * 60
            case .tenMinutes: return 10 * 60
            case .thirtyMinutes: return 30 * 60
            case .never: return nil
            }
        }

        public static let standard: RepeatInterval = .fiveMinutes
    }

    public var pumpDisconnectDelay: PumpDisconnectDelay
    private var off: Set<NotificationBroker.Category>
    /// The categories that still alert while faBolus's quiet mode is on: while quiet, every other
    /// notification comes silently, to the list only.
    private var alertWhileQuiet: Set<NotificationBroker.Category>
    /// The `offByDefault` categories the user turned on.
    private var on: Set<NotificationBroker.Category> = []
    /// Every one of faBolus's notifications is off but the bolus result: for someone who gets the same alerts
    /// from another app. The bolus result answers the user's own dose, which no other app can report, so it
    /// still posts (`notifies`). The app still shows everything, and an unknown bolus outcome still blocks
    /// the next bolus and shows its banner.
    public var allAlertsOff = false
    /// How often an alert that repeats until acknowledged comes again. Read it through `repeatSeconds(for:)`.
    public var repeatInterval: RepeatInterval = .standard
    /// How far the user lets each category push past one notification; absent is as far as it asks.
    private var escalationLimits: [NotificationBroker.Category: AlertEscalation] = [:]
    /// The alarm channels the user turned off.
    private var channelsOff: Set<AlarmChannel> = []
    /// The pump's glucose and sensor alerts whose own switch the user has set. One absent follows its category's
    /// switch, which covered it before it had its own, so an update changes nothing by itself.
    private var pumpSwitches: [PumpAlertSwitch: Bool] = [:]
    /// The pump's glucose and sensor alerts whose own choice while quiet the user has set. One absent follows its
    /// category's, which covered it before it had its own.
    private var quietSwitches: [PumpAlertSwitch: Bool] = [:]

    /// Categories that start off: advice rather than safety, which the user asks for.
    public static let offByDefault: Set<NotificationBroker.Category> = [.missedMeal]

    /// What alerts while quiet until the user changes it: the bedtime check, which comes as the user goes to
    /// sleep, often as the same Focus turns quiet mode on, and would go unseen if it came silently; and the backup
    /// CGM's urgent low, which comes only while the pump has no reading and so can't warn of the low itself.
    public static let defaultAlertWhileQuiet: Set<NotificationBroker.Category> = [.bedtimeCheck, .urgentLowGlucose]

    /// What alerted while quiet before the urgent low was among the defaults. A policy saved then holds this whether
    /// the user chose it or never looked, so nothing is changed for them: they are asked (`asksAboutUrgentLow`).
    static let earlierAlertWhileQuiet: Set<NotificationBroker.Category> = [.bedtimeCheck]

    /// The user has been asked whether the backup CGM's urgent low sounds while quiet, or started with it so.
    private var askedAboutUrgentLow = true

    /// Every category on but the `offByDefault` ones, with the standard disconnect delay, and only the bedtime
    /// check and the backup CGM's urgent low alerting while quiet.
    public init(pumpDisconnectDelay: PumpDisconnectDelay = .standard) {
        self.pumpDisconnectDelay = pumpDisconnectDelay
        off = []
        alertWhileQuiet = Self.defaultAlertWhileQuiet
    }

    /// The settings of someone who used faBolus before the urgent low alerted while quiet and never saved any.
    public static var beforeUrgentLowWhileQuiet: AlertPolicy {
        var policy = AlertPolicy()
        policy.alertWhileQuiet = earlierAlertWhileQuiet
        policy.askedAboutUrgentLow = false
        return policy
    }

    /// Whether to ask, once, if the backup CGM's urgent low should sound while quiet: it is on, it comes silently
    /// while quiet, and the user may never have chosen that.
    public var asksAboutUrgentLow: Bool {
        !askedAboutUrgentLow && notifies(.urgentLowGlucose) && !alertsWhileQuiet(.urgentLowGlucose)
    }

    /// The user's answer: they aren't asked again.
    public mutating func answerUrgentLowWhileQuiet(_ sounds: Bool) {
        setAlertsWhileQuiet(sounds, for: .urgentLowGlucose)
    }

    /// Whether `category` still alerts while quiet mode is on. The bolus result always does: nothing
    /// silences it.
    public func alertsWhileQuiet(_ category: NotificationBroker.Category) -> Bool {
        category == .bolusReconciliation || alertWhileQuiet.contains(category)
    }

    /// Let `category` alert while quiet, or not. The bolus result can't be quieted.
    public mutating func setAlertsWhileQuiet(_ on: Bool, for category: NotificationBroker.Category) {
        guard category != .bolusReconciliation else { return }
        // Setting it anywhere answers the question.
        if category == .urgentLowGlucose { askedAboutUrgentLow = true }
        // As for the switches (`setOn`): "Pump problems & reminders" leaves the Control-IQ alerts as they are.
        for alert in PumpAlertSwitch.allCases where alert.category == category {
            quietSwitches[alert] = category == .pumpAlert ? alertsWhileQuiet(alert) : nil
        }
        if on { alertWhileQuiet.insert(category) } else { alertWhileQuiet.remove(category) }
    }

    /// Whether `alert` still alerts while quiet mode is on.
    public func alertsWhileQuiet(_ alert: PumpAlertSwitch) -> Bool {
        quietSwitches[alert] ?? alertsWhileQuiet(alert.category)
    }

    public mutating func setAlertsWhileQuiet(_ on: Bool, for alert: PumpAlertSwitch) { quietSwitches[alert] = on }

    /// Whether `category` notifies. The bolus result is always on.
    public func isOn(_ category: NotificationBroker.Category) -> Bool {
        switch category {
        case .bolusReconciliation: return true
        case .pumpDisconnect: return pumpDisconnectDelay != .never
        case _ where Self.offByDefault.contains(category): return on.contains(category)
        default: return !off.contains(category)
        }
    }

    /// Turn a category on or off. Turning the bolus result off does nothing. "Pump disconnected" is off
    /// when its delay is `never`, so turning it off sets `never` and turning it back on restores the
    /// standard delay.
    public mutating func setOn(_ on: Bool, for category: NotificationBroker.Category) {
        for alert in PumpAlertSwitch.allCases where alert.category == category {
            // "Pump problems" is every other pump alert, so the Control-IQ ones, which have switches of their own,
            // keep what they show now. The CGM category is only its alerts, so setting it sets them all.
            pumpSwitches[alert] = category == .pumpAlert ? isOn(alert) : nil
        }
        switch category {
        case .bolusReconciliation:
            return
        case .pumpDisconnect:
            if !on {
                pumpDisconnectDelay = .never
            } else if pumpDisconnectDelay == .never {
                pumpDisconnectDelay = .standard
            }
        case _ where Self.offByDefault.contains(category):
            if on { self.on.insert(category) } else { self.on.remove(category) }
        default:
            if on { off.remove(category) } else { off.insert(category) }
        }
    }

    /// Whether the phone shows `alert`, on a pump whose alerts are cleared on its own screen.
    public func isOn(_ alert: PumpAlertSwitch) -> Bool { pumpSwitches[alert] ?? isOn(alert.category) }

    public mutating func setOn(_ on: Bool, for alert: PumpAlertSwitch) { pumpSwitches[alert] = on }

    /// Whether `category` is posted for a pump with this `ceiling` (`PumpCapabilities.maxAlertEscalation`): as
    /// `notifies(_:)`, except that a pump alert that can only be cleared from the phone always is.
    public func notifies(_ category: NotificationBroker.Category, ceiling: AlertEscalation) -> Bool {
        category.mustBeCleared(ceiling: ceiling) || notifies(category)
    }

    /// Whether `category` is posted at all: the category on, and all alerts on unless it is the bolus result,
    /// which turning all alerts off leaves alone.
    public func notifies(_ category: NotificationBroker.Category) -> Bool {
        (!allAlertsOff || !category.canBeTurnedOff) && isOn(category)
    }

    /// How far `category` may push past one notification: `.critical` (as far as it asks) unless the user
    /// lowered it.
    public func escalationLimit(for category: NotificationBroker.Category) -> AlertEscalation {
        escalationLimits[category] ?? .critical
    }

    public mutating func setEscalationLimit(_ limit: AlertEscalation, for category: NotificationBroker.Category) {
        escalationLimits[category] = limit == .critical ? nil : limit
    }

    /// How often `category` comes again while it repeats until acknowledged, or `nil` for once. The bolus
    /// result, which nothing silences, keeps repeating under `never`, at the standard interval: an unknown
    /// outcome blocks the next bolus and a dose given blind could be a double dose, so one notice that's
    /// missed shouldn't be all. Its own row ("Once") is how the user stops it repeating.
    public func repeatSeconds(for category: NotificationBroker.Category) -> TimeInterval? {
        if repeatInterval == .never && !category.canBeTurnedOff { return RepeatInterval.standard.seconds }
        return repeatInterval.seconds
    }

    /// Whether an alarm may sound on `channel`. All are on until the user turns one off.
    public func isChannelOn(_ channel: AlarmChannel) -> Bool { !channelsOff.contains(channel) }

    public mutating func setChannel(_ channel: AlarmChannel, on: Bool) {
        if on { channelsOff.remove(channel) } else { channelsOff.insert(channel) }
    }

    /// The categories settings shows a switch for, in settings order.
    public static var switchableCategories: [NotificationBroker.Category] {
        NotificationBroker.Category.allCases.filter { $0.canBeTurnedOff && $0.deliversAsNotification }
    }

    // Categories are stored by raw value so an unknown one (written by a later build, or renamed) is
    // dropped instead of failing the whole decode, which would turn every category back on unnoticed.
    private enum CodingKeys: String, CodingKey {
        case pumpDisconnectDelay, off, on, alertWhileQuiet, allAlertsOff, escalationLimits, channelsOff,
            repeatInterval, pumpSwitches, quietSwitches, askedAboutUrgentLow
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let delay = try? c.decodeIfPresent(String.self, forKey: .pumpDisconnectDelay)
        pumpDisconnectDelay = delay.flatMap(PumpDisconnectDelay.init(rawValue:)) ?? .standard
        let raw = (try? c.decodeIfPresent([String].self, forKey: .off)) ?? []
        // Only categories with a plain switch are kept; the bolus result and the disconnect delay never
        // come from this list.
        off = Set(
            raw.compactMap(NotificationBroker.Category.init(rawValue:))
                .filter { $0.canBeTurnedOff && $0 != .pumpDisconnect })
        let rawOn = (try? c.decodeIfPresent([String].self, forKey: .on)) ?? []
        on = Set(rawOn.compactMap(NotificationBroker.Category.init(rawValue:)).filter(Self.offByDefault.contains))
        // A policy saved before quiet mode existed gets the default; one saved since keeps the user's choice,
        // an empty list included.
        if let quiet = (try? c.decodeIfPresent([String].self, forKey: .alertWhileQuiet)) ?? nil {
            alertWhileQuiet = Set(quiet.compactMap(NotificationBroker.Category.init(rawValue:)))
        } else {
            alertWhileQuiet = Self.earlierAlertWhileQuiet
        }
        askedAboutUrgentLow = (try? c.decodeIfPresent(Bool.self, forKey: .askedAboutUrgentLow)) ?? false
        allAlertsOff = (try? c.decodeIfPresent(Bool.self, forKey: .allAlertsOff)) ?? false
        // A limit for an unknown category or of an unknown level is dropped: that category asks as far as it
        // does, the safe side of a setting that can't be read.
        let limits = (try? c.decodeIfPresent([String: Int].self, forKey: .escalationLimits)) ?? [:]
        for (raw, level) in limits {
            if let category = NotificationBroker.Category(rawValue: raw), let limit = AlertEscalation(rawValue: level),
                limit != .critical
            {
                escalationLimits[category] = limit
            }
        }
        let channels = (try? c.decodeIfPresent([String].self, forKey: .channelsOff)) ?? []
        channelsOff = Set(channels.compactMap(AlarmChannel.init(rawValue:)))
        // A policy saved before the setting existed, or with an interval a later build added, repeats at the
        // standard interval.
        let interval = try? c.decodeIfPresent(String.self, forKey: .repeatInterval)
        repeatInterval = interval.flatMap(RepeatInterval.init(rawValue:)) ?? .standard
        // One a later build added is dropped: that alert follows its category.
        let switches = (try? c.decodeIfPresent([String: Bool].self, forKey: .pumpSwitches)) ?? [:]
        for (raw, on) in switches { if let alert = PumpAlertSwitch(rawValue: raw) { pumpSwitches[alert] = on } }
        let quietly = (try? c.decodeIfPresent([String: Bool].self, forKey: .quietSwitches)) ?? [:]
        for (raw, on) in quietly { if let alert = PumpAlertSwitch(rawValue: raw) { quietSwitches[alert] = on } }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pumpDisconnectDelay.rawValue, forKey: .pumpDisconnectDelay)
        try c.encode(off.map(\.rawValue).sorted(), forKey: .off)
        try c.encode(on.map(\.rawValue).sorted(), forKey: .on)
        try c.encode(alertWhileQuiet.map(\.rawValue).sorted(), forKey: .alertWhileQuiet)
        try c.encode(askedAboutUrgentLow, forKey: .askedAboutUrgentLow)
        try c.encode(allAlertsOff, forKey: .allAlertsOff)
        try c.encode(
            Dictionary(uniqueKeysWithValues: escalationLimits.map { ($0.key.rawValue, $0.value.rawValue) }),
            forKey: .escalationLimits)
        try c.encode(channelsOff.map(\.rawValue).sorted(), forKey: .channelsOff)
        try c.encode(repeatInterval.rawValue, forKey: .repeatInterval)
        try c.encode(
            Dictionary(uniqueKeysWithValues: pumpSwitches.map { ($0.key.rawValue, $0.value) }), forKey: .pumpSwitches)
        try c.encode(
            Dictionary(uniqueKeysWithValues: quietSwitches.map { ($0.key.rawValue, $0.value) }), forKey: .quietSwitches)
    }
}
