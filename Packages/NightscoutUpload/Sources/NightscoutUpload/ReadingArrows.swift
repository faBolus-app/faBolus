import Foundation
import faBolusCore

/// The pump's own trend arrows, by the time of the reading each came with. The pump's history has none, so an arrow is
/// noted while its reading is the current one; a reading from before the app ran, or while the pump was away, has none.
/// Kept in memory only: what the site was given stays there (`SentLedger`).
public struct ReadingArrows: Equatable, Sendable {
    private struct Arrow: Equatable, Sendable {
        let date: Date
        let trend: GlucoseTrend
    }

    /// A sensor reads every 5 minutes. An arrow read later than this after a reading may be the next one's.
    static let current: TimeInterval = 5 * 60 - PumpState.sameReadingSlack
    static let kept: TimeInterval = 7 * 86_400

    /// By `slot`, so a reading is looked for in three places only.
    private var arrows: [Int: Arrow] = [:]

    public init() {}

    /// The pump gave `trend` for its reading from `date`. The first arrow a reading gets stays.
    public mutating func note(_ trend: GlucoseTrend, for date: Date, now: Date) {
        let age = now.timeIntervalSince(date)
        guard age < Self.current, age > -PumpState.sameReadingSlack, arrow(at: date) == nil else { return }
        arrows = arrows.filter { now.timeIntervalSince($0.value.date) < Self.kept }
        arrows[Self.slot(date)] = Arrow(date: date, trend: trend)
    }

    /// The live reading and its record in the history are placed through clock reads that may differ by a moment.
    func arrow(at date: Date) -> GlucoseTrend? {
        let slot = Self.slot(date)
        return (slot - 1...slot + 1).compactMap { arrows[$0] }
            .filter { abs($0.date.timeIntervalSince(date)) < PumpState.sameReadingSlack }
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.trend
    }

    private static func slot(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 / PumpState.sameReadingSlack).rounded(.down))
    }
}

extension GlucoseTrend {
    /// Nightscout's name for the arrow.
    var nightscoutDirection: String {
        switch self {
        case .upUp: "DoubleUp"
        case .up: "SingleUp"
        case .rising: "FortyFiveUp"
        case .flat: "Flat"
        case .falling: "FortyFiveDown"
        case .down: "SingleDown"
        case .downDown: "DoubleDown"
        }
    }
}
