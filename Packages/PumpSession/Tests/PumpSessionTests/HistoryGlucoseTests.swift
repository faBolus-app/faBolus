import Foundation
import HistoryStore
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The pump's glucose records: LOW and HIGH are a status beside the number, and a reading's own time is a field beside
/// the time the pump logged it (types 256 and 399, as pumpX2 and tconnectsync have them). The values are made up.
@MainActor
@Suite struct HistoryGlucoseTests {
    private static let clock: UInt32 = 595_000_000
    private let anchor = PumpClockAnchor(pumpTime: clock, phoneTime: Date(timeIntervalSince1970: 1_800_000_000))

    /// A record logged `logged` seconds before now, of a reading measured `measured` seconds before now.
    private func record(
        _ type: Int, _ sequence: UInt32, status: Int = 0, mgdl: Int, logged: UInt32, measured: UInt32? = nil,
        dataType: UInt8 = 1
    ) -> [UInt8] {
        ScriptedPump.record(
            typeId: type, pumpTime: Self.clock - logged, sequence: sequence,
            body: le16(status) + [dataType, 0, 6, 0] + le16(mgdl) + le32(Self.clock - (measured ?? logged)))
    }

    private func glucose(_ records: [[UInt8]]) -> [GlucoseReading] {
        HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime, pump: 77).glucose
    }

    private func ago(_ seconds: TimeInterval) -> Date { anchor.phoneTime.addingTimeInterval(-seconds) }

    /// A G6's number is 0 with either; a G7's LOW came with 38.
    @Test(arguments: [(256, 0), (399, 38)]) func aLowIsKeptBelowTheSensorsRange(type: Int, mgdl: Int) {
        #expect(glucose([record(type, 1, status: 2, mgdl: mgdl, logged: 60)]).map(\.mgdl) == [39])
    }

    @Test(arguments: [(256, 0), (399, 402)]) func aHighIsKeptAboveTheSensorsRange(type: Int, mgdl: Int) {
        #expect(glucose([record(type, 1, status: 1, mgdl: mgdl, logged: 60)]).map(\.mgdl) == [401])
    }

    /// 6 is "do not show, do not store"; 9 has no known meaning.
    @Test(arguments: [6, 9]) func aStatusThatIsntAReadingIsDropped(status: Int) {
        #expect(glucose([record(399, 1, status: status, mgdl: 120, logged: 60)]).isEmpty)
    }

    /// Four readings the pump got after a dropout, logged in the second the sensor came back.
    @Test(arguments: [256, 399]) func readingsThatArriveLateKeepTheTimesTheyWereMeasured(type: Int) throws {
        let late: [UInt32] = [1260, 960, 660, 360]
        let readings = glucose(
            late.enumerated().map { i, measured in
                record(type, UInt32(i + 1), mgdl: 100 + i, logged: 60, measured: measured, dataType: 2)
            } + [record(type, 5, mgdl: 104, logged: 60)])
        #expect(readings.map(\.date) == [ago(1260), ago(960), ago(660), ago(360), ago(60)])
        // The record is still named by the time the pump logged it.
        #expect(readings.first?.record == PumpRecordID(pump: 77, sequence: 1, pumpTime: Self.clock - 60))

        let store = try GlucoseHistoryStore(inMemory: true)
        store.ingestGlucose(readings, sourceID: "pump", priority: 50)
        #expect(store.glucose(in: ago(3600)...ago(0)).map(\.mgdl) == [100, 101, 102, 103, 104])
    }

    /// With no time of its own, one after it was logged, or one over a day before, a reading keeps the logged time.
    @Test func aTimeThatCantBeRightIsNotUsed() {
        let unset = ScriptedPump.record(
            typeId: 256, pumpTime: Self.clock - 60, sequence: 1, body: [0, 0, 1, 0, 6, 0] + le16(110))
        let records = [
            unset, record(256, 2, mgdl: 111, logged: 360, measured: 60),
            record(256, 3, mgdl: 112, logged: 660, measured: 660 + 90_000)
        ]
        #expect(glucose(records).map(\.date) == [ago(60), ago(360), ago(660)])
    }
}
