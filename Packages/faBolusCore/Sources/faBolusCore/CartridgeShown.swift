import Foundation

/// The cartridge as every surface shows it: the dashboard, the watch, the widgets, the Live Activity and Siri
/// decide from this one rule, so none shows units the pump's gauge says are gone. Built from values already
/// judged current; a value past its window comes in as `nil`.
public struct CartridgeShown: Sendable, Hashable {
    /// The level the pump reported, while current.
    public var levelUnits: Double?
    /// The pump's home screen shows a "+" before the units.
    public var plus: Bool
    /// Where low and empty come from on this pump (`PumpReadPlan.cartridgeLow`).
    public var lowFrom: PumpReadPlan.CartridgeLowSource
    /// The gauge's status while current, kept only on a pump whose plan takes low and empty from it.
    public var gauge: CartridgeGauge?
    /// The pump's low-insulin level while current, which a pump whose plan compares against it is low below.
    public var lowThresholdUnits: Double?

    public init(
        levelUnits: Double?, plus: Bool, lowFrom: PumpReadPlan.CartridgeLowSource, gauge: CartridgeGauge?,
        lowThresholdUnits: Double?
    ) {
        self.levelUnits = levelUnits
        self.plus = plus
        self.lowFrom = lowFrom
        self.gauge = lowFrom == .gauge ? gauge : nil
        self.lowThresholdUnits = lowThresholdUnits
    }

    /// The level as it was read, whatever its age: 0 when the gauge read in the same reply said empty, so a
    /// level reported past its window is never more than the pump said was there. A t:slim's gauge is never
    /// taken (`lowFrom`).
    public static func levelAsRead(
        _ level: Observed<Double>, gauge: Observed<CartridgeGauge>?, lowFrom: PumpReadPlan.CartridgeLowSource
    ) -> Double {
        guard lowFrom == .gauge, let gauge, gauge.measuredAt == level.measuredAt, gauge.value == .empty else {
            return level.value
        }
        return 0
    }

    /// The gauge says the cartridge is empty.
    public var isEmpty: Bool { gauge == .empty }

    /// The units to show while the level is current: none when the gauge says empty, whatever level was read,
    /// as Tandem's Mobi app shows it.
    public var units: Double? { levelUnits.map { isEmpty ? 0 : $0 } }

    /// The units as the phone writes them ("+200 U", "0 U"), while the level is current.
    public var unitsText: String? { levelUnits.map(text) }

    /// `level` as shown: "0 U" on an empty cartridge, else the units with the pump's "+" before them.
    public func text(_ level: Double) -> String {
        isEmpty ? "0 U" : (plus ? "+" : "") + String(format: "%.0f U", level)
    }

    /// The cartridge is low: below the pump's low-insulin level, as t:connect marks it, or low or empty by the
    /// gauge's own status on a pump whose plan takes it from there, as Tandem's Mobi app does.
    public var isLow: Bool {
        switch lowFrom {
        case .gauge: return gauge == .low || gauge == .empty
        case .threshold:
            guard let levelUnits, let lowThresholdUnits else { return false }
            return levelUnits < lowThresholdUnits
        }
    }

    /// The gauge's word for the cartridge ("Low", "Empty"), or nil while it says neither.
    public var status: String? {
        switch gauge {
        case .low: return "Low"
        case .empty: return "Empty"
        case .normal, .plus, nil: return nil
        }
    }
}

extension PumpState {
    /// The cartridge as shown at `now`, with each value judged on the pump-status window `window`.
    public func cartridgeShown(within window: TimeInterval, now: Date) -> CartridgeShown {
        CartridgeShown(
            levelUnits: reservoirUnits?.valueIfFresh(within: window, now: now),
            plus: insulinPlus?.valueIfFresh(within: window, now: now) == true,
            lowFrom: capabilities.readPlan.cartridgeLow,
            gauge: cartridgeGauge?.valueIfFresh(within: window, now: now),
            lowThresholdUnits: insulinLowThresholdUnits?.valueIfFresh(within: window, now: now))
    }
}
