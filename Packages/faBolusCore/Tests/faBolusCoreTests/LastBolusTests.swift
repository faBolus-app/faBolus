import Foundation
import Testing

@testable import faBolusCore

/// The last bolus is the newer of the pump's status (read only after a bolus the phone delivered) and the
/// pump's history (every bolus, the pump's own screen's too): a later bolus is never missed.
@Suite struct LastBolusTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func status(_ age: TimeInterval, programmed: Double = 2.5, delivered: Double? = 2.1) -> DoseEntry {
        DoseEntry(startDate: now.addingTimeInterval(-age), programmedUnits: programmed, deliveredUnits: delivered)
    }

    func record(_ age: TimeInterval, units: Double) -> RecordedBolus {
        RecordedBolus(at: now.addingTimeInterval(-age), units: units)
    }

    func marker(_ age: TimeInterval, units: Double) -> BolusMarker {
        BolusMarker(date: now.addingTimeInterval(-age), units: units)
    }

    @Test func nothingKnown() {
        #expect(LastBolus.newest(status: nil, history: nil) == nil)
    }

    @Test func theStatusAloneKeepsTheUnitsAskedFor() throws {
        let b = try #require(LastBolus.newest(status: status(600), history: nil))
        #expect(b.units == 2.1 && b.programmedUnits == 2.5 && !b.fromHistory)
        #expect(b.at == now.addingTimeInterval(-600))
        #expect(LastBolus.newest(status: status(600, delivered: nil), history: nil)?.units == 2.5)
    }

    /// A bolus given on the pump's own screen after the phone's.
    @Test func aLaterHistoryBolusIsTheLast() throws {
        let b = try #require(LastBolus.newest(status: status(3 * 3600), history: record(600, units: 1)))
        #expect(b.units == 1 && b.fromHistory && b.programmedUnits == nil)
    }

    /// A same-size record after the phone's bolus may be a second bolus: it's taken, never dropped.
    @Test func aSameSizeRecordAfterThePhonesBolusIsTaken() {
        #expect(LastBolus.newest(status: status(600), history: record(500, units: 2.1))?.fromHistory == true)
    }

    @Test func anOlderRecordKeepsTheStatus() {
        #expect(LastBolus.newest(status: status(600), history: record(3600, units: 4))?.fromHistory == false)
        // Within the clock anchor's slack it counts as at the start.
        #expect(LastBolus.newest(status: status(600), history: record(601, units: 2.1))?.fromHistory == true)
    }

    @Test func theNewestRecordAndNoneFromTheFuture() {
        let markers = [marker(3600, units: 1), marker(60, units: 2), marker(-3600, units: 9)]
        #expect(LastBolus.newestRecord(markers, now: now) == record(60, units: 2))
        #expect(LastBolus.newestRecord([], now: now) == nil)
    }

    @Test func aRecordDatedAheadBeyondClockSkewIsNotYetRecorded() {
        let skew = GlucoseFreshness.futureSkewTolerance
        #expect(record(60, units: 1).isRecorded(asOf: now))
        #expect(record(-skew, units: 1).isRecorded(asOf: now))
        #expect(!record(-skew - 1, units: 1).isRecorded(asOf: now))
    }
}
