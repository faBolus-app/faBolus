// Adapted from LoopKit/LoopKit `a5beee96`: the round-down rule of
// `PumpManager.roundToSupportedBolusVolume` (DeviceManager/PumpManager.swift, © 2018 LoopKit Authors) and the
// decimal tolerance of `matchingOrTruncatedValue(from:withinDecimalPlaces:)` (Extensions/FloatingPoint.swift,
// © 2020 LoopKit Authors), MIT License.

import Foundation

/// Tandem's bolus volumes, its smallest bolus and its step, and the rounding of a calculated dose to a
/// step. A pump's own values are its `PumpCapabilities`; both Tandem pumps use these.
public enum BolusVolume {
    /// Tandem's minimum bolus, units.
    public static let minimumUnits = 0.05
    /// Tandem's step: a calculated dose is a whole number of these.
    public static let stepUnits = 0.05

    /// A value this close to a step is that step, so binary error can't turn 2.30 U into 2.25 U.
    private static let tolerance = 1e-6

    /// The largest step that isn't above `units`, as LoopKit rounds a recommendation: never up, so a
    /// rounded dose is never more than the calculator's number. Zero for a non-finite or non-positive value.
    /// `step` is the pump's step, a whole fraction of a unit.
    public static func roundedDown(_ units: Double, step: Double = stepUnits) -> Double {
        guard units.isFinite, units > 0, step.isFinite, step > 0, step <= 1 else { return 0 }
        // Whole steps per unit, so 0.05 U steps count exactly 20 to the unit.
        let stepsPerUnit = (1 / step).rounded()
        let steps = units * stepsPerUnit
        let nearest = steps.rounded()
        let whole = abs(nearest - steps) <= tolerance * stepsPerUnit ? nearest : steps.rounded(.down)
        return whole / stepsPerUnit
    }
}
