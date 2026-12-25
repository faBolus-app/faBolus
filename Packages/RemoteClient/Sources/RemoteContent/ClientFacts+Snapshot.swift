import Foundation
import RemoteClient
import RemoteProtocol
import StatusContent
import faBolusCore

extension ClientFacts {
    /// What the phone last said as the snapshot its own widgets draw from, so the Mac shows each value, and stops
    /// showing it as current, by the same rules. `nil` before anything has come.
    ///
    /// Every time in it is put on this Mac's clock from the value's age now (`ReceivedStatus.age`), so it is built
    /// afresh for each drawing and never kept.
    public func snapshot(readings: [HistoryPayload.Point] = []) -> StatusSnapshot? {
        guard let status, let config else { return nil }
        let p = status.payload
        let now = now.date
        func observed<V, T>(_ timed: Timed<V>?, _ value: (V) -> T) -> Observed<T>? {
            timed.map {
                let at = now.addingTimeInterval(-TimeInterval(status.age($0, now: self.now)))
                return Observed(value($0.value), measuredAt: at, receivedAt: at)
            }
        }
        func date(_ at: Int) -> Date { now.addingTimeInterval(-TimeInterval(status.age(of: at, now: self.now))) }
        return StatusSnapshot(
            glucose: observed(p.glucose) {
                PumpGlucose(mgdl: $0.mgdl, trend: $0.trend.flatMap(Self.trend), outOfRange: Self.outOfRange($0.caution))
            },
            insulinOnBoard: observed(p.insulinOnBoardMilliunits, Self.units),
            reservoirUnits: observed(p.reservoirMilliunits, Self.units),
            battery: observed(p.battery) { PumpBattery(percent: $0.percent, isCharging: $0.charging) },
            basal: observed(p.basal, Self.basal),
            controlIQ: nil,
            lastBolus: observed(p.lastBolusMilliunits, Self.units),
            lastAutoCorrection: p.lastAutoCorrectionAt.map(date),
            connected: p.pumpLink == .connected, publishedAt: date(p.sentAt),
            recent: readings.map { .init(t: date($0.at), mgdl: $0.mgdl) },
            freshness: Self.freshness(config), unit: .mgdl,
            plotFloorMgdl: config.plotFloorMgdl, plotCeilingMgdl: config.plotCeilingMgdl,
            plotStyle: config.plotStyle == .line ? .line : .dots)
    }

    private static func units(_ milliunits: Int) -> Double { Double(milliunits) / 1000 }

    private static func trend(_ token: TrendToken) -> GlucoseTrend? {
        switch token {
        case .flat: return .flat
        case .up: return .up
        case .upUp: return .upUp
        case .rising: return .rising
        case .down: return .down
        case .downDown: return .downDown
        case .falling: return .falling
        }
    }

    /// The pump marked its reading beyond what the CGM measures: the number is only the edge.
    private static func outOfRange(_ caution: GlucoseCautionToken?) -> GlucoseOutOfRange? {
        switch caution {
        case .low: return .low
        case .high: return .high
        default: return nil
        }
    }

    private static func basal(_ reading: BasalReading) -> BasalDeliveryState {
        switch reading {
        case .active(let rate): return .active(unitsPerHour: units(rate))
        case .tempRate(let rate, let percent): return .tempRate(unitsPerHour: units(rate), percent: percent)
        case .suspended: return .suspended
        case .basalIQSuspended: return .basalIQSuspended
        }
    }

    /// The phone's own windows, from its config. A window of 0 there counts nothing as current, here as there.
    private static func freshness(_ config: WatchConfig) -> FreshnessThresholds {
        func seconds(_ minutes: Int) -> TimeInterval { minutes > 0 ? TimeInterval(minutes * 60) : -1 }
        let stale = seconds(config.glucoseStaleMinutes)
        return FreshnessThresholds(
            glucoseStaleAfter: stale,
            glucoseHideAfter: config.glucoseHideDelayMinutes.map { max(0, stale) + TimeInterval($0 * 60) },
            maxIncludableGlucoseAge: seconds(config.glucoseIncludableMinutes),
            insulinOnBoardStaleAfter: seconds(config.iobStaleMinutes),
            therapyStaleAfter: seconds(config.therapyStaleMinutes),
            pumpStatusStaleAfter: seconds(config.pumpStatusStaleMinutes))
    }
}
