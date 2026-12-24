import Foundation

/// An entry a bolus entry starts with: the food from the missed-meal alert when the user turned pre-fill on, which
/// the phone's bolus screen takes and so does the watch's (sent with the alert), or the fingerstick just sent as a
/// CGM calibration, which only the phone's takes. Only a starting value: the user sees it in the calculator and
/// confirms the dose there, as for any other.
public enum BolusPrefill: Equatable, Sendable {
    /// Grams, for the calculator with carb entry on.
    case carbs(grams: Double)
    /// Insulin units for the food, for the calculator with carb entry off (the estimate over the pump's carb
    /// ratio).
    case foodUnits(Double)
    /// A fingerstick the user entered moments ago, as the typed glucose the calculator corrects from, and when it was
    /// entered: faBolus put it in the field, so it counts only as long as a CGM reading would.
    case glucose(mgdl: Int, measuredAt: Date)
}
