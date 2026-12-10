import Foundation

/// The user's alert settings: each category on or off, and how long the pump may be unreachable before
/// "Pump disconnected" notifies. Urgency isn't a setting; it is fixed per category.
///
/// Absent from a stored blob means on, so a fresh install, a category added later and a blob that
/// fails to decode all land on "on", never on silence. The advisory categories in `offByDefault` are the
/// exception: they notify only once the user turns them on, and land on "off" the same way.
public struct AlertPolicy: Sendable, Hashable, Codable {
    /// How long the pump may stay unreachable before "Pump disconnected" notifies. `never` turns the
    /// category off (owner decision 2026-11-01).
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

        /// The default (owner decision 2026-11-01): quiet through brief drops.
        public static let standard: PumpDisconnectDelay = .fifteenMinutes
    }

    public var pumpDisconnectDelay: PumpDisconnectDelay
    private var off: Set<NotificationBroker.Category>
    /// The categories that still alert while faBolus's quiet mode is on: while quiet, every other
    /// notification comes silently, to the list only.
    private var alertWhileQuiet: Set<NotificationBroker.Category>
    /// The `offByDefault` categories the user turned on.
    private var on: Set<NotificationBroker.Category> = []

    /// Categories that start off: advice rather than safety, which the user asks for (owner, 2026-12-10).
    public static let offByDefault: Set<NotificationBroker.Category> = [.missedMeal]

    /// What alerts while quiet until the user changes it: the bedtime check, which comes as the user goes to
    /// sleep, often as the same Focus turns quiet mode on, and would go unseen if it came silently.
    public static let defaultAlertWhileQuiet: Set<NotificationBroker.Category> = [.bedtimeCheck]

    /// Every category on but the `offByDefault` ones, with the standard disconnect delay, and only the bedtime
    /// check alerting while quiet.
    public init(pumpDisconnectDelay: PumpDisconnectDelay = .standard) {
        self.pumpDisconnectDelay = pumpDisconnectDelay
        off = []
        alertWhileQuiet = Self.defaultAlertWhileQuiet
    }

    /// Whether `category` still alerts while quiet mode is on. The bolus result always does: nothing
    /// silences it.
    public func alertsWhileQuiet(_ category: NotificationBroker.Category) -> Bool {
        category == .bolusReconciliation || alertWhileQuiet.contains(category)
    }

    /// Let `category` alert while quiet, or not. The bolus result can't be quieted.
    public mutating func setAlertsWhileQuiet(_ on: Bool, for category: NotificationBroker.Category) {
        guard category != .bolusReconciliation else { return }
        if on { alertWhileQuiet.insert(category) } else { alertWhileQuiet.remove(category) }
    }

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

    /// The categories settings shows a switch for, in settings order.
    public static var switchableCategories: [NotificationBroker.Category] {
        NotificationBroker.Category.allCases.filter { $0.canBeTurnedOff && $0.deliversAsNotification }
    }

    // Categories are stored by raw value so an unknown one (written by a later build, or renamed) is
    // dropped instead of failing the whole decode, which would turn every category back on unnoticed.
    private enum CodingKeys: String, CodingKey { case pumpDisconnectDelay, off, on, alertWhileQuiet }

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
            alertWhileQuiet = Self.defaultAlertWhileQuiet
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pumpDisconnectDelay.rawValue, forKey: .pumpDisconnectDelay)
        try c.encode(off.map(\.rawValue).sorted(), forKey: .off)
        try c.encode(on.map(\.rawValue).sorted(), forKey: .on)
        try c.encode(alertWhileQuiet.map(\.rawValue).sorted(), forKey: .alertWhileQuiet)
    }
}
