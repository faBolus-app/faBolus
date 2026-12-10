import Foundation

/// A logged carb entry as the carb math takes it: grams at a time, with an absorption time when one is
/// known (nil takes the model's default). faBolus's own value type for `CarbEntry`.
public struct CarbEntryValue: CarbEntry, Equatable, Sendable {
    public let startDate: Date
    public let grams: Double
    public let absorptionTime: TimeInterval?

    public init(startDate: Date, grams: Double, absorptionTime: TimeInterval? = nil) {
        self.startDate = startDate
        self.grams = grams
        self.absorptionTime = absorptionTime
    }
}
