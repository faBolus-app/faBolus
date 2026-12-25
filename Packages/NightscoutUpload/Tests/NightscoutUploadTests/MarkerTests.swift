import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

/// Fingersticks, calibrations, and the times in Exercise and Sleep.
@Suite struct MarkerTests {
    private func mode(_ kind: PumpMarker.Kind, at minute: Double, _ sequence: UInt32) -> PumpMarker {
        PumpMarker(date: minutes(minute), kind: kind, record: record(sequence))
    }

    private func modes(
        _ markers: [PumpMarker], _ coverage: UploadBuilder.Coverage, choices: UploadChoices = everything()
    ) -> [UploadItem] {
        builder(choices).items(PumpRecords(markers: markers), coverage: coverage).filter { $0.kind == .mode }
    }

    @Test func aFingerstickIsABGCheckAndACalibrationSaysSo() throws {
        let markers = [
            PumpMarker(date: t0, kind: .fingerstick, mgdl: 104, record: record(1)),
            PumpMarker(date: minutes(1), kind: .calibration, mgdl: 108, record: record(2))
        ]
        let sent = try builder().items(PumpRecords(markers: markers), coverage: nil).map { try object($0.body) }
        #expect(sent.map { $0["eventType"] as? String } == ["BG Check", "BG Check"])
        #expect(sent.map { $0["glucose"] as? Int } == [104, 108])
        #expect(sent.map { $0["notes"] as? String } == [nil, "CGM calibration"])
        #expect(sent.allSatisfy { $0["glucoseType"] as? String == "Finger" && $0["units"] as? String == "mg/dl" })
        #expect(sent.allSatisfy { $0["insulin"] == nil && $0["carbs"] == nil && $0["duration"] == nil })
    }

    @Test func eachTimeInAModeRunsToTheNext() {
        // Noted twice, and Exercise straight after Sleep.
        let markers = [
            mode(.normal, at: 0, 1), mode(.sleep, at: 10, 2), mode(.sleep, at: 20, 3), mode(.exercise, at: 70, 4),
            mode(.normal, at: 100, 5)
        ]
        let sent = modes(markers, held(1...9, syncedAt: 200)).compactMap(\.treatment)
        #expect(sent.map(\.eventType) == [.sleep, .exercise])
        #expect(sent.map(\.createdAt) == [minutes(10), minutes(70)] && sent.map(\.duration) == [60, 30])
    }

    @Test func controlIQsOwnChangesSayWhatItMayDo() throws {
        let marker = PumpMarker(
            date: t0, kind: .controlChange, control: .closedLoop, previousControl: .openLoop, record: record(1))
        let items = builder().items(PumpRecords(markers: [marker]), coverage: held(1...1, syncedAt: 1))
        let sent = try object(#require(items.first).body)
        #expect(items.count == 1 && sent["eventType"] as? String == "Control-IQ Change")
        #expect(sent["controlIQChange"] as? [String: String] == ["state": "closedLoop", "previous": "openLoop"])
        #expect(sent["duration"] == nil && sent["insulin"] == nil)
        var choices = everything()
        choices.turnOff(.modes)
        #expect(builder(choices).items(PumpRecords(markers: [marker]), coverage: nil).isEmpty)
    }

    @Test func oneStillRunningGrowsUnderOneName() throws {
        let start = [mode(.sleep, at: 10, 2)]
        var site = FakeSite(), ledger = SentLedger(site: "a")
        try sync(modes(start, held(1...9, syncedAt: 60)), &ledger, &site)
        let first = try #require(site.treatments.values.first?["duration"] as? Double)
        #expect(first > 50 && first <= 60)
        try sync(modes(start + [mode(.normal, at: 90, 10)], held(1...12, syncedAt: 95)), &ledger, &site)
        #expect(site.treatments.count == 1 && site.treatments.values.first?["duration"] as? Double == 80)
    }

    @Test func aModeWithNoEndOnRecordStopsAfterADay() {
        let sent = modes([mode(.exercise, at: 0, 2)], held(1...9, syncedAt: 3 * 1440))
        #expect(sent.first?.treatment?.duration == 1440)
    }

    @Test func nothingIsGuessedAcrossAGapInTheLog() {
        let markers = [mode(.sleep, at: 10, 2), mode(.normal, at: 60, 20)]
        #expect(modes(markers, held(1...5, 15...30, syncedAt: 70)).isEmpty)
        #expect(modes(markers, held(1...30, syncedAt: 70)).count == 1)
    }

    @Test func eachHasItsOwnSwitchAndStartsWhenTurnedOn() {
        let records = PumpRecords(markers: [
            PumpMarker(date: minutes(5), kind: .fingerstick, mgdl: 104, record: record(1)), mode(.sleep, at: 10, 2),
            mode(.normal, at: 60, 3), mode(.sleep, at: 70, 4), mode(.normal, at: 80, 5)
        ])
        let coverage = held(1...9, syncedAt: 200)
        var choices = UploadChoices()
        choices.turnOn(.fingersticks, from: t0)
        #expect(builder(choices).items(records, coverage: coverage).map(\.kind) == [.check])
        choices.turnOff(.fingersticks)
        choices.turnOn(.modes, from: minutes(65))
        #expect(builder(choices).items(records, coverage: coverage).map(\.date) == [minutes(70)])
    }
}
