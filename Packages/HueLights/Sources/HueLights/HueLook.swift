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

    /// The dim white shown for a missing or stale reading: never brighter than the mode's own brightness.
    static let dimWhiteBrightness: Double = 10

    var isLit: Bool {
        if case .lit = self { return true }
        return false
    }
}

/// What a look is showing. A light the user switches off stays off while what it showed lasts, and lights
/// again only for something more urgent.
public enum HueLookSource: Sendable, Hashable, Codable {
    case glucose
    case alert(HueAlertGroup)

    /// Lower is more urgent: the alert groups in their priority order, then the glucose color.
    var urgency: Int {
        switch self {
        case .alert(let group): HueAlertGroup.allCases.firstIndex(of: group) ?? HueAlertGroup.allCases.count
        case .glucose: HueAlertGroup.allCases.count
        }
    }

    func isMoreUrgent(than other: HueLookSource) -> Bool { urgency < other.urgency }
}

/// A look and what it shows; `source` is `nil` exactly when the look is `.release`.
public struct HueDecision: Sendable, Hashable {
    public var look: HueLook
    public var source: HueLookSource?

    public init(look: HueLook, source: HueLookSource?) {
        self.look = look
        self.source = source
    }

    static let release = HueDecision(look: .release, source: nil)
}

/// Everything the lights are decided from, at one moment: what the phone knows, and whether a Focus asks
/// for night.
public struct HueConditions: Sendable, Hashable {
    public var status: PhoneStatus
    /// A Focus whose faBolus filter asks for night is on.
    public var focusAsksForNight: Bool

    public init(status: PhoneStatus, focusAsksForNight: Bool) {
        self.status = status
        self.focusAsksForNight = focusAsksForNight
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
        decision(settings, conditions).look
    }

    /// The look for `settings` under `conditions`, and what it shows.
    public static func decision(_ settings: HueSettings, _ conditions: HueConditions) -> HueDecision {
        guard settings.enabled, !settings.targets.isEmpty else { return .release }
        let status = conditions.status
        let night = settings.isNight(focusAsksForNight: conditions.focusAsksForNight)
        let mode: HueDayMode
        if night {
            mode = settings.nightMode == .glucose ? .glucose : .alerts
        } else {
            mode = settings.dayMode
        }
        let brightness =
            night
            ? clamped(settings.nightBrightness, to: HueSettings.nightBrightnessRange, fallback: faintest)
            : clamped(settings.dayBrightness, to: HueSettings.brightnessRange, fallback: 60)
        switch mode {
        case .off:
            return .release
        case .glucose:
            // Fresh by the measurement time, or nothing: a stale reading never shows a band's color.
            guard
                let reading = status.glucose?.valueIfFresh(within: status.freshness.glucoseStaleAfter, now: status.now)
            else {
                switch settings.staleBehavior {
                case .off: return HueDecision(look: .off, source: .glucose)
                case .dimWhite:
                    return HueDecision(
                        look: .lit(.white, brightness: min(brightness, dimWhiteBrightness)), source: .glucose)
                }
            }
            return HueDecision(
                look: .lit(
                    HueGlucoseBand.classify(reading).color(inRangeWhite: settings.inRangeWhite), brightness: brightness),
                source: .glucose)
        case .alerts:
            let showing = HueAlertGroup.showing(status.conditions, freshness: status.freshness, now: status.now)
            for group in HueAlertGroup.allCases where showing.contains(group) {
                let style = settings.style(for: group)
                guard style.enabled else { continue }
                return HueDecision(look: .lit(style.color, brightness: brightness), source: .alert(group))
            }
            return .release
        }
    }

    static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
