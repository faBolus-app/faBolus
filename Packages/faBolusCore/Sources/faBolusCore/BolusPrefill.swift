import Foundation

/// A food entry a bolus entry starts with, from the missed-meal alert when the user turned pre-fill on: the
/// phone's bolus screen takes it, and so does the watch's (sent with the alert). Only a starting value: the
/// user sees it in the calculator and confirms the dose there, as for any other.
public enum BolusPrefill: Equatable, Sendable {
    /// Grams, for the calculator with carb entry on.
    case carbs(grams: Double)
    /// Insulin units for the food, for the calculator with carb entry off (the estimate over the pump's carb
    /// ratio).
    case foodUnits(Double)
}
