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

/// An unknown outcome review for a pump with no screen: what faBolus sent and the pump's own record, side by
/// side. The phone's banner and a remote both clear from one.
public struct UnknownOutcomeReview: Sendable, Equatable, Identifiable {
    /// The unknown outcomes the review clears, oldest first.
    public let outcomes: [RemoteBolusLedger.Entry]
    public let pump: PumpRecordsReview
    public var id: Date { pump.readAt }

    /// The pump names one of the outcomes' boluses as running: nothing can be cleared until it ends.
    public var stillRunning: Bool { outcomes.contains { $0.bolusId.map(pump.runningBolusIds.contains) ?? false } }

    public init(outcomes: [RemoteBolusLedger.Entry], pump: PumpRecordsReview) {
        self.outcomes = outcomes
        self.pump = pump
    }

    /// When each outcome became unknown, which is when faBolus last heard of the bolus.
    public static func unknownSince(_ entry: RemoteBolusLedger.Entry) -> Date {
        if case .unknown(let since) = entry.outcome { return since }
        return entry.updatedAt
    }
}
