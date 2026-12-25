import Foundation

/// What the lights do in the day.
public enum HueDayMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// faBolus leaves the lights alone.
    case off
    /// The current glucose band's color, all the time.
    case glucose
    /// Dark (or as the user left them) until an alert, then that alert's color.
    case alerts

    public var label: String {
        switch self {
        case .off: "Off"
        case .glucose: "Glucose color"
        case .alerts: "Alerts only"
        }
    }
}

/// What the lights do at night, always at the faintest brightness a bulb holds.
public enum HueNightMode: String, Sendable, Hashable, Codable, CaseIterable {
    case glucose
    case alerts

    public var label: String {
        switch self {
        case .glucose: "Glucose color"
        case .alerts: "Alerts only"
        }
    }
}

/// What a glucose-color light shows while there is no current reading. Never the last reading's color: a
/// stale value must not look current.
public enum HueStaleBehavior: String, Sendable, Hashable, Codable, CaseIterable {
    case dimWhite
    case off

    public var label: String {
        switch self {
        case .dimWhite: "Dim white"
        case .off: "Turn off"
        }
    }
}

/// A light, room or zone on the bridge that faBolus drives.
public struct HueTarget: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case light, room, zone
    }

    public var kind: Kind
    /// The CLIP v2 resource id of the light, room or zone.
    public var resourceID: String
    public var name: String

    public var id: String { "\(kind.rawValue)/\(resourceID)" }

    public init(kind: Kind, resourceID: String, name: String) {
        self.kind = kind
        self.resourceID = resourceID
        self.name = name
    }
}

/// When an alert lights the lights (`HueSettings.reach`).
public enum HueAlertReach: Sendable, Hashable, CaseIterable {
    /// No bridge is paired.
    case notSetUp
    case never, byDay, atNight, always
}

/// How one alert group lights the bulbs.
public struct HueAlertStyle: Sendable, Hashable, Codable {
    public var enabled: Bool
    public var color: HueColor

    public init(enabled: Bool, color: HueColor) {
        self.enabled = enabled
        self.color = color
    }
}

/// The user's choices for the lights. Saved as one value, so a mode change and the colors it uses can't be
/// read half-applied.
public struct HueSettings: Sendable, Hashable, Codable {
    public var enabled: Bool
    public var targets: [HueTarget]
    public var dayMode: HueDayMode
    /// The day modes' brightness, percent of the bulb's maximum.
    public var dayBrightness: Double
    public var nightMode: HueNightMode
    /// The night modes' brightness, percent; 0, the default, is the faintest each bulb holds.
    public var nightBrightness: Double
    /// Night by the user's own switch, whatever the Focus.
    public var nightByManualSwitch: Bool
    /// Night while a Focus whose faBolus filter asks for it is on.
    public var nightFollowsFocus: Bool
    public var staleBehavior: HueStaleBehavior
    /// The in-range band shows white instead of green.
    public var inRangeWhite: Bool
    /// Per alert group, by `HueAlertGroup.rawValue`. A group missing here uses its default.
    var alertStyles: [String: HueAlertStyle]

    public static let brightnessRange: ClosedRange<Double> = 1...100
    /// Night starts at 0: CLIP v2's lowest level, not off.
    public static let nightBrightnessRange: ClosedRange<Double> = 0...100

    public init() {
        enabled = false
        targets = []
        dayMode = .off
        dayBrightness = 60
        nightMode = .alerts
        nightBrightness = 0
        nightByManualSwitch = false
        nightFollowsFocus = true
        staleBehavior = .dimWhite
        inRangeWhite = false
        alertStyles = [:]
    }

    public func style(for group: HueAlertGroup) -> HueAlertStyle {
        alertStyles[group.rawValue] ?? group.defaultStyle
    }

    public mutating func setStyle(_ style: HueAlertStyle, for group: HueAlertGroup) {
        alertStyles[group.rawValue] = style
    }

    /// Whether night applies, given whether a Focus currently asks for it.
    public func isNight(focusAsksForNight: Bool) -> Bool {
        nightByManualSwitch || (nightFollowsFocus && focusAsksForNight)
    }

    /// The user has some way to make it night: the switch, or a Focus.
    public var canBeNight: Bool { nightByManualSwitch || nightFollowsFocus }

    /// When an alert in `group` would light the lights, for the pages that say where an alert reaches the user: the same
    /// rules as `HueLook.decision`, for a day or a night with nothing more urgent showing.
    public func reach(of group: HueAlertGroup, paired: Bool) -> HueAlertReach {
        guard paired else { return .notSetUp }
        guard enabled, !targets.isEmpty else { return .never }
        guard style(for: group).enabled else { return .never }
        // Night by the switch lasts all day.
        let day = !nightByManualSwitch && dayMode == .alerts
        let night = canBeNight && nightMode == .alerts
        switch (day, night) {
        case (true, true): return .always
        case (false, true): return nightByManualSwitch ? .always : .atNight
        // With no way to make it night, by day is always.
        case (true, false): return canBeNight ? .byDay : .always
        case (false, false): return .never
        }
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, targets, dayMode, dayBrightness, nightMode, nightBrightness, nightByManualSwitch,
            nightFollowsFocus
        case staleBehavior, inRangeWhite, alertStyles
    }

    // Each field falls back to its default on its own, the house pattern for saved values: a field a later
    // build adds or changes must not reset every other choice.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HueSettings()
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        enabled = field(.enabled, d.enabled)
        targets = field(.targets, d.targets)
        dayMode = field(.dayMode, d.dayMode)
        let brightness = field(.dayBrightness, d.dayBrightness)
        dayBrightness = brightness.isFinite ? min(max(brightness, Self.brightnessRange.lowerBound), 100) : 60
        nightMode = field(.nightMode, d.nightMode)
        let night = field(.nightBrightness, d.nightBrightness)
        nightBrightness = night.isFinite ? min(max(night, 0), 100) : 0
        nightByManualSwitch = field(.nightByManualSwitch, d.nightByManualSwitch)
        nightFollowsFocus = field(.nightFollowsFocus, d.nightFollowsFocus)
        staleBehavior = field(.staleBehavior, d.staleBehavior)
        inRangeWhite = field(.inRangeWhite, d.inRangeWhite)
        alertStyles = field(.alertStyles, d.alertStyles)
    }
}
