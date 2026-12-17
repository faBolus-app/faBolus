import Foundation

/// The pump's last bolus and IOB, just read, for reviewing an unknown outcome on a pump with no screen.
public struct PumpRecordsReview: Sendable, Equatable {
    /// The pump's last finished bolus, or `nil` when it reports none.
    public let lastBolus: DoseEntry?
    public let insulinOnBoardUnits: Double
    /// When both were read, on the phone's clock.
    public let readAt: Date

    public init(lastBolus: DoseEntry?, insulinOnBoardUnits: Double, readAt: Date) {
        self.lastBolus = lastBolus
        self.insulinOnBoardUnits = insulinOnBoardUnits
        self.readAt = readAt
    }

    /// How long a review stays usable for clearing: a reading older than this isn't "just read".
    public static let usableFor: TimeInterval = 2 * 60
}
