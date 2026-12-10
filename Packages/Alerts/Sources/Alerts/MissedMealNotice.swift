import Foundation

/// A missed meal to announce: what Loop's detector found and when its notification rules say to post it.
/// Advice only: it carries the detector's carb estimate for an optional pre-fill the user turns on, and
/// nothing in the alert pipeline doses or fills a bolus.
public struct MissedMealNotice: Sendable, Hashable, Codable {
    /// When the meal likely began.
    public var mealStart: Date
    /// The detector's estimate, grams, already clamped to the pump's max bolus times its carb ratio (Loop's
    /// clamp).
    public var estimatedCarbs: Double
    /// When to post it: nil at once. Loop delays a notice while its own autobolus finishes.
    public var fireDate: Date?
    /// When it stops being relevant (the meal's start plus Loop's slow absorption time).
    public var expiresAt: Date

    public init(mealStart: Date, estimatedCarbs: Double, fireDate: Date?, expiresAt: Date) {
        self.mealStart = mealStart
        self.estimatedCarbs = estimatedCarbs
        self.fireDate = fireDate
        self.expiresAt = expiresAt
    }
}
