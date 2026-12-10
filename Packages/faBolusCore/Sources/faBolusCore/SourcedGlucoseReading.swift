import Foundation

/// A stored glucose reading with the source it came from (a glucose source's ID, or "pump"), dated by
/// measurement time.
public struct SourcedGlucoseReading: Sendable, Equatable {
    public let date: Date
    public let mgdl: Int
    public let sourceID: String

    public init(date: Date, mgdl: Int, sourceID: String) {
        self.date = date
        self.mgdl = mgdl
        self.sourceID = sourceID
    }
}
