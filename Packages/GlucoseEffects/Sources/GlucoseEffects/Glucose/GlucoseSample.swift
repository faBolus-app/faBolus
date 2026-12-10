import Foundation

/// A glucose reading as the effect math takes it: a value in mg/dL at its measurement time, from one
/// source. faBolus's own value type for `GlucoseSampleValue` (LoopAlgorithm's concrete types are its test
/// fixtures). `counteractionEffects` compares only samples with the same provenance, so a change between two
/// sensors is never read as glucose moving.
public struct GlucoseSample: GlucoseSampleValue, Equatable, Sendable {
    public let provenanceIdentifier: String
    public let startDate: Date
    public let mgdl: Double
    public let isDisplayOnly: Bool
    public let wasUserEntered: Bool

    public init(
        provenanceIdentifier: String, startDate: Date, mgdl: Double, isDisplayOnly: Bool = false,
        wasUserEntered: Bool = false
    ) {
        self.provenanceIdentifier = provenanceIdentifier
        self.startDate = startDate
        self.mgdl = mgdl
        self.isDisplayOnly = isDisplayOnly
        self.wasUserEntered = wasUserEntered
    }
}
