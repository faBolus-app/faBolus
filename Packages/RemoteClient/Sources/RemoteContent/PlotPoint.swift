import Foundation
import RemoteClient
import StatusContent

/// A reading on a remote's chart.
public struct PlotPoint: Sendable, Equatable, Identifiable {
    public var id: Date { at }
    public let at: Date
    /// The reading itself, which gives its color.
    public let mgdl: Int
    /// Where it is drawn: off the plot it sits on the edge.
    public let drawn: Int
    /// Readings with no gap between them share a line.
    public let run: Int
    public var isOffPlot: Bool { drawn != mgdl }

    /// Longer than two readings apart isn't joined: the line would draw glucose nobody measured.
    static let joined: TimeInterval = 11 * 60

    /// The phone's plot range; the usual one until its settings have come.
    public static func bounds(_ facts: ClientFacts) -> ClosedRange<Int> {
        guard let config = facts.config, config.plotFloorMgdl < config.plotCeilingMgdl else { return 40...400 }
        return config.plotFloorMgdl...config.plotCeilingMgdl
    }

    public static func points(_ readings: [StatusSnapshot.Point], in bounds: ClosedRange<Int>) -> [PlotPoint] {
        var run = 0
        var last: Date?
        return readings.map { reading in
            if let last, reading.t.timeIntervalSince(last) > joined { run += 1 }
            last = reading.t
            return PlotPoint(
                at: reading.t, mgdl: reading.mgdl,
                drawn: min(bounds.upperBound, max(bounds.lowerBound, reading.mgdl)), run: run)
        }
    }
}
