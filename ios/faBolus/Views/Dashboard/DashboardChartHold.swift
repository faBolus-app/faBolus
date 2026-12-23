import Foundation
import faBolusCore

/// What the dashboard's chart and statistics draw.
struct DashboardChartData {
    var readings: [GlucoseReading]
    var iob: [IOBSample]
    var boluses: [BolusMarker]
    var deliveryChanges: [DeliveryChange]
    var now: Date

    /// The same points, by time and value: each gets a new `id` whenever the history is built again.
    func hasSamePoints(as other: Self) -> Bool {
        readings.elementsEqual(other.readings) { $0.date == $1.date && $0.mgdl == $1.mgdl }
            && iob.elementsEqual(other.iob) { $0.date == $1.date && $0.iob == $1.iob }
            && boluses.elementsEqual(other.boluses) {
                $0.date == $1.date && $0.units == $1.units && $0.bolusId == $1.bolusId
            }
            && deliveryChanges == other.deliveryChanges
    }
}

/// Holds what the dashboard's chart draws between the pump's updates, which come every few seconds and mostly
/// change nothing on it. Drawing it is the app's heaviest work: done for each of them behind a locked screen, it
/// kept the main thread too busy to answer the watch, and iOS killed the app for the processor time.
///
/// In the background the chart stays as it was; nobody sees it. The reading above it isn't held.
@MainActor
final class DashboardChartHold {
    /// How far the chart's right edge may fall behind the time while nothing on it changes.
    static let maxLag: TimeInterval = 60

    private var held: DashboardChartData?

    func data(_ latest: DashboardChartData, inBackground: Bool) -> DashboardChartData {
        if let held {
            if inBackground { return held }
            let lag = latest.now.timeIntervalSince(held.now)
            if lag >= 0, lag < Self.maxLag, latest.hasSamePoints(as: held) { return held }
        }
        held = latest
        return latest
    }
}
