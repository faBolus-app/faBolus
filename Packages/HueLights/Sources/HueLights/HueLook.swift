import Foundation
import faBolusCore

/// What the chosen lights should be doing.
public enum HueLook: Sendable, Hashable, Codable {
    /// faBolus lets go: each light goes back to what it was before faBolus took it (off, if it was off).
    case release
    /// Off, while faBolus holds the lights.
    case off
    /// On in `color` at `brightness` percent. `HueLook.faintest` is the lowest the bulb holds.
    case lit(HueColor, brightness: Double)

    /// CLIP v2 takes a brightness of 0 as the lowest the bulb can hold, not as off; off is `on: false`.
    public static let faintest: Double = 0

    /// The dim white shown for a missing or stale reading in the day: never brighter than the day's own.
    static let dimWhiteBrightness: Double = 10
}

/// Everything the lights are decided from, at one moment.
public struct HueConditions: Sendable, Hashable {
    /// The reading the phone's dashboard shows (the pump's, or the backup source's while the pump's is
    /// stale), with its measurement time.
    public var glucose: Observed<PumpGlucose>?
    public var freshness: FreshnessThresholds
    /// The notifications the phone is showing.
    public var alerts: [HueAlertInput]
    /// A Focus whose faBolus filter asks for night is on.
    public var focusAsksForNight: Bool
    public var now: Date

    public init(
        glucose: Observed<PumpGlucose>?, freshness: FreshnessThresholds, alerts: [HueAlertInput],
        focusAsksForNight: Bool, now: Date
    ) {
        self.glucose = glucose
        self.freshness = freshness
        self.alerts = alerts
        self.focusAsksForNight = focusAsksForNight
        self.now = now
    }
}

/// The glucose band a light shows. Five bands: the app's four, with very low apart from low.
public enum HueGlucoseBand: Sendable, Hashable, CaseIterable {
    case veryLow, low, inRange, high, veryHigh

    public static func classify(_ glucose: PumpGlucose) -> HueGlucoseBand {
        // A reading beyond the sensor's range is only its edge: it is at least as far out as that edge.
        switch glucose.outOfRange {
        case .low: return .veryLow
        case .high: return .veryHigh
        case nil: break
        }
        if glucose.mgdl < GlucoseThresholds.veryLow { return .veryLow }
        switch GlucoseRange.classify(glucose.mgdl) {
        case .low: return .low
        case .inRange: return .inRange
        case .high: return .high
        case .urgentHigh: return .veryHigh
        }
    }

    public func color(inRangeWhite: Bool) -> HueColor {
        switch self {
        case .veryLow: .deepRed
        case .low: .red
        case .inRange: inRangeWhite ? .white : .green
        case .high: .yellow
        case .veryHigh: .orange
        }
    }
}

extension HueLook {
    /// The look for `settings` under `conditions`. Pure, so every rule is tested without a bridge.
    public static func decide(_ settings: HueSettings, _ conditions: HueConditions) -> HueLook {
        guard settings.enabled, !settings.targets.isEmpty else { return .release }
        let night = settings.isNight(focusAsksForNight: conditions.focusAsksForNight)
        let mode: HueDayMode
        if night {
            mode = settings.nightMode == .glucose ? .glucose : .alerts
        } else {
            mode = settings.dayMode
        }
        let brightness = night ? faintest : clampedBrightness(settings.dayBrightness)
        switch mode {
        case .off:
            return .release
        case .glucose:
            // Fresh by the measurement time, or nothing: a stale reading never shows a band's color.
            guard
                let reading = conditions.glucose?.valueIfFresh(
                    within: conditions.freshness.glucoseStaleAfter, now: conditions.now)
            else {
                switch settings.staleBehavior {
                case .off: return .off
                case .dimWhite: return .lit(.white, brightness: night ? faintest : min(brightness, dimWhiteBrightness))
                }
            }
            return .lit(
                HueGlucoseBand.classify(reading).color(inRangeWhite: settings.inRangeWhite), brightness: brightness)
        case .alerts:
            let showing = Set(conditions.alerts.map(HueAlertGroup.classify))
            for group in HueAlertGroup.allCases where showing.contains(group) {
                let style = settings.style(for: group)
                if style.enabled { return .lit(style.color, brightness: brightness) }
            }
            return .release
        }
    }

    static func clampedBrightness(_ value: Double) -> Double {
        guard value.isFinite else { return 60 }
        return min(max(value, HueSettings.brightnessRange.lowerBound), HueSettings.brightnessRange.upperBound)
    }
}
