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

    /// The pump notes any glucose from a phone as typed. Only one faBolus knows the user typed is a fingerstick.
    @Test func aPhonesGlucoseIsAFingerstickOnlyWhenTyped() {
        func bolus(
            _ sequence: UInt32, at minute: Double, typed: Bool?, glucose: Int = 120, pump: UInt32 = pumpA
        ) -> PumpBolus {
            let used = typed.map { BolusCalculation(glucose: glucose, glucoseTyped: $0, pump: pump) }
            return PumpBolus(
                date: minutes(minute), units: 3, bolusId: Int(sequence),
                detail: BolusDetail(bolusId: Int(sequence), phoneCalculation: used), record: record(sequence))
        }
        func isSent(_ boluses: [PumpBolus]) -> Bool {
            let marker = PumpMarker(date: minutes(10), kind: .phoneGlucose, mgdl: 120, record: record(5))
            let sent = builder().items(PumpRecords(boluses: boluses, markers: [marker]), coverage: nil)
            return sent.contains { $0.kind == .check }
        }
        #expect(isSent([bolus(6, at: 12, typed: true)]))
        #expect(!isSent([bolus(6, at: 12, typed: false)]))
        // Another app's bolus, no bolus yet, one from before, another pump's of the same number, and another value.
        #expect(!isSent([bolus(6, at: 12, typed: nil)]))
        #expect(!isSent([]))
        #expect(!isSent([bolus(4, at: 8, typed: true)]))
        #expect(!isSent([bolus(6, at: 12, typed: true, pump: pumpB)]))
        #expect(!isSent([bolus(6, at: 12, typed: true, glucose: 121)]))
        // The first bolus after it is its own, not a later one with the same value typed.
        #expect(!isSent([bolus(6, at: 12, typed: false), bolus(8, at: 40, typed: true)]))
        // The pump's numbers say which came after, also when its clock was read or set between the two.
        #expect(isSent([bolus(6, at: 9, typed: true)]))
        #expect(!isSent([bolus(4, at: 11, typed: true)]))
        // The longest extended bolus starts a little after its glucose.
        #expect(isSent([bolus(6, at: 10 + 8 * 60 + 1, typed: true)]))
        #expect(!isSent([bolus(6, at: 10 + 11 * 60, typed: true)]))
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

    @Test func aModeSaysHowItBegan() throws {
        let markers = [
            PumpMarker(date: minutes(1), kind: .sleep, bySchedule: true, record: record(1)),
            PumpMarker(date: minutes(9), kind: .exercise, plannedMinutes: 30, record: record(2)),
            PumpMarker(date: minutes(20), kind: .sleep, bySchedule: false, record: record(3)),
            mode(.exercise, at: 30, 4), mode(.normal, at: 40, 5)
        ]
        let sent = try modes(markers, held(1...9, syncedAt: 50)).map {
            try object($0.body)["modeStart"] as? NSDictionary
        }
        #expect(sent == [["startedBy": "schedule"], ["plannedMinutes": 30], ["startedBy": "user"], nil])
    }

    /// Each with the switch it belongs to, and none as insulin.
    @Test func aRefusedBolusAndChargingAreEventsOfTheirOwn() throws {
        let records = PumpRecords(markers: [
            PumpMarker(date: t0, kind: .autoBolusRejected, record: record(1)),
            PumpMarker(date: minutes(1), kind: .chargingStarted, record: record(2)),
            PumpMarker(date: minutes(2), kind: .chargingStopped, record: record(3))
        ])
        func types(_ choice: UploadChoices.Choice) throws -> [String?] {
            var choices = UploadChoices()
            choices.turnOn(choice, from: .distantPast)
            let sent = try builder(choices).items(records, coverage: nil).map { try object($0.body) }
            #expect(sent.allSatisfy { $0["insulin"] == nil && $0["duration"] == nil })
            return sent.map { $0["eventType"] as? String }
        }
        #expect(try types(.modes) == ["Control-IQ Bolus Rejected"])
        #expect(try types(.statusAndChanges) == ["Pump Charging Started", "Pump Charging Stopped"])
        #expect(try types(.bolusesAndCarbs).isEmpty)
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

    // MARK: What Control-IQ aims for

    private func targets(_ markers: [PumpMarker], syncedAt: Double) throws -> [[String: Any]] {
        try builder().items(PumpRecords(markers: markers), coverage: held(1...9, syncedAt: syncedAt))
            .filter { $0.kind == .target }.map { try object($0.body) }
    }

    @Test func eachModeHasControlIQsTarget() throws {
        let sent = try targets(
            [mode(.sleep, at: 10, 2), mode(.exercise, at: 70, 4), mode(.normal, at: 100, 5)], syncedAt: 200)
        #expect(
            sent.allSatisfy { $0["eventType"] as? String == "Temporary Target" && $0["units"] as? String == "mg/dl" })
        #expect(sent.map { $0["targetBottom"] as? Double } == [112.5, 140])
        #expect(sent.map { $0["targetTop"] as? Double } == [120, 160])
        #expect(sent.map { $0["duration"] as? Double } == [60, 30])
        #expect(sent.map { $0["reason"] as? String } == ["Sleep", "Exercise"])
    }

    /// An app counts down to the end it is given.
    @Test func exerciseSetToEndSaysWhenUntilItDoes() throws {
        let start = PumpMarker(date: t0, kind: .exercise, plannedMinutes: 90, record: record(2))
        #expect(try targets([start], syncedAt: 20).first?["duration"] as? Double == 90)
        #expect(try targets([start, mode(.normal, at: 40, 3)], syncedAt: 50).first?["duration"] as? Double == 40)
        let late = try #require(try targets([start], syncedAt: 120).first?["duration"] as? Double)
        #expect(late > 110 && late <= 130)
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
        #expect(builder(choices).items(records, coverage: coverage).map(\.date) == [minutes(70), minutes(70)])
    }
}
