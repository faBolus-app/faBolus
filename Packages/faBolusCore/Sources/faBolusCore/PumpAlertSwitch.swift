import Foundation

/// The pump's glucose and sensor alerts that each have a phone switch of their own, on a pump whose alerts are cleared
/// on its own screen. Several can warn of the same thing (Control-IQ low, Low glucose and Fixed low can all come in
/// one low), so settings lists them by what they warn of (`Topic`) and never joins them.
///
/// A pump without a screen has none of these switches: its alerts can only be cleared from faBolus, so they always
/// come (`NotificationBroker.decide`).
public enum PumpAlertSwitch: String, Sendable, Hashable, Codable, CaseIterable {
    case controlIQLow, lowGlucose, fixedLow, falling
    case controlIQHigh, highGlucose, rising
    case sensor

    /// What the alert warns of: the settings page it is on.
    public enum Topic: Sendable, Hashable, CaseIterable {
        case low, high, sensor

        /// The name of its page, and of its row wherever it has one.
        public var title: String {
            switch self {
            case .low: return "Low glucose"
            case .high: return "High glucose"
            case .sensor: return "Sensor problems"
            }
        }

        /// The alerts that warn of it, in settings order.
        public var alerts: [PumpAlertSwitch] { PumpAlertSwitch.allCases.filter { $0.topic == self } }
    }

    /// The switch `alert` follows, or nil for one under "Pump problems" (alarms, reminders and every other alert).
    /// The ids are the pump's notification bits as TandemKit names them.
    public init?(_ alert: PumpAlert) {
        guard !alert.isMalfunction else { return nil }
        switch (alert.kind, alert.id) {
        case (.alert, 51): self = .controlIQLow
        case (.alert, 50): self = .controlIQHigh
        case (.cgmAlert, 1): self = .fixedLow
        case (.cgmAlert, 3): self = .lowGlucose
        case (.cgmAlert, 2): self = .highGlucose
        case (.cgmAlert, 5), (.cgmAlert, 6): self = .rising
        case (.cgmAlert, 7), (.cgmAlert, 8): self = .falling
        default:
            guard NotificationRules.category(for: alert) == .pumpCgmAlert else { return nil }
            self = .sensor
        }
    }

    /// The category the alert is posted under, whose switch covered it before it had its own.
    public var category: NotificationBroker.Category {
        switch self {
        case .controlIQLow, .controlIQHigh: return .pumpAlert
        case .lowGlucose, .fixedLow, .falling, .highGlucose, .rising, .sensor: return .pumpCgmAlert
        }
    }

    public var topic: Topic {
        switch self {
        case .controlIQLow, .lowGlucose, .fixedLow, .falling: return .low
        case .controlIQHigh, .highGlucose, .rising: return .high
        case .sensor: return .sensor
        }
    }

    /// The settings label.
    public var label: String {
        switch self {
        case .controlIQLow: return "Control-IQ low"
        case .lowGlucose: return "Low glucose"
        case .fixedLow: return "Fixed low"
        case .falling: return "Falling"
        case .controlIQHigh: return "Control-IQ high"
        case .highGlucose: return "High glucose"
        case .rising: return "Rising"
        case .sensor: return "Sensor problems"
        }
    }
}
