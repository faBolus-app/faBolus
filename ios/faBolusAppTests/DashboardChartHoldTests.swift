import Foundation
import Testing
import faBolusCore

@testable import faBolus

/// The dashboard's chart is drawn for what changes on it, not for every pump update, and never in the background.
@MainActor
@Suite struct DashboardChartHoldTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Built anew each time, as the history is: the same points with new identities.
    private func data(_ mgdl: [Int] = [100, 110, 120], at seconds: TimeInterval) -> DashboardChartData {
        DashboardChartData(
            readings: mgdl.enumerated().map { i, v in GlucoseReading(date: t0 + Double(i * 300), mgdl: v) },
            iob: [IOBSample(date: t0, iob: 1)], boluses: [BolusMarker(date: t0, units: 2, bolusId: 7)],
            deliveryChanges: [], now: t0 + 900 + seconds)
    }

    @Test func updatesThatChangeNothingOnItDontRedraw() {
        let hold = DashboardChartHold()
        let first = hold.data(data(at: 0), inBackground: false)
        for s in stride(from: 5.0, to: 60, by: 5) {
            let next = hold.data(data(at: s), inBackground: false)
            #expect(next.now == first.now && next.readings == first.readings, "the very same points")
        }
        #expect(hold.data(data(at: 60), inBackground: false).now == t0 + 960, "time moves on it once a minute")
    }

    @Test func aNewReadingShowsAtOnce() {
        let hold = DashboardChartHold()
        _ = hold.data(data(at: 0), inBackground: false)
        let next = hold.data(data([100, 110, 120, 130], at: 5), inBackground: false)
        #expect(next.readings.last?.mgdl == 130 && next.now == t0 + 905)
    }

    @Test func nothingIsDrawnInTheBackgroundAndEverythingOnReturn() {
        let hold = DashboardChartHold()
        let shown = hold.data(data(at: 0), inBackground: false)
        for s in stride(from: 5.0, to: 7200, by: 300) {
            let held = hold.data(data([100, 110, 120, Int(s) % 200 + 60], at: s), inBackground: true)
            #expect(held.now == shown.now && held.readings == shown.readings)
        }
        let back = hold.data(data([100, 110, 120, 99], at: 7200), inBackground: false)
        #expect(back.readings.last?.mgdl == 99 && back.now == t0 + 8100)
    }

    /// The phone's clock set back: the chart follows it rather than wait for the time to catch up.
    @Test func aClockSetBackIsFollowed() {
        let hold = DashboardChartHold()
        _ = hold.data(data(at: 600), inBackground: false)
        #expect(hold.data(data(at: 0), inBackground: false).now == t0 + 900)
    }
}
