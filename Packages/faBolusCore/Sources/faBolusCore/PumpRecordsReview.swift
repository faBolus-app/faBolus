import Foundation

/// The pump's last bolus and IOB, just read, for reviewing an unknown outcome on a pump with no screen.
public struct PumpRecordsReview: Sendable, Equatable {
    /// The pump's last finished bolus, or `nil` when it reports none.
    public let lastBolus: DoseEntry?
    /// The pump's last finished extended bolus's later part, or `nil` when it reports none.
    public let lastExtendedBolus: DoseEntry?
    public let insulinOnBoardUnits: Double
    /// The bolus IDs the pump names as running: its bolus in progress and an extended bolus's later part. An
    /// unknown outcome among them can't be cleared: the pump may still be delivering it.
    public let runningBolusIds: Set<Int>
    /// When all were read, on the phone's clock.
    public let readAt: Date

    public init(
        lastBolus: DoseEntry?, lastExtendedBolus: DoseEntry? = nil, insulinOnBoardUnits: Double,
        runningBolusIds: Set<Int> = [], readAt: Date
    ) {
        self.lastBolus = lastBolus
        self.lastExtendedBolus = lastExtendedBolus
        self.insulinOnBoardUnits = insulinOnBoardUnits
        self.runningBolusIds = runningBolusIds
        self.readAt = readAt
    }

    /// How long a review stays usable for clearing: a reading older than this isn't "just read".
    public static let usableFor: TimeInterval = 2 * 60
}
