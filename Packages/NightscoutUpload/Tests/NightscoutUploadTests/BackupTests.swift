import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

/// The backup CGM's readings go only where the pump has none, and no time gets two.
@Suite struct BackupTests {
    private func pump(_ minute: Double, _ sequence: UInt32) -> PumpRecords.Glucose {
        .init(date: minutes(minute), mgdl: 100, record: record(sequence))
    }

    private func backup(_ at: Double..., pumpReadingAt: Double? = nil) -> BackupGlucose {
        BackupGlucose(
            readings: at.map { GlucoseReading(date: minutes($0), mgdl: 80) }, pumpReadingAt: pumpReadingAt.map(minutes))
    }

    /// The minutes the site has a reading for after another upload of what the phone holds.
    private func send(
        _ pump: [PumpRecords.Glucose], _ backup: BackupGlucose?, _ ledger: inout SentLedger, _ site: inout FakeSite
    ) throws -> [Double] {
        let items = builder().items(PumpRecords(glucose: pump), coverage: nil, backup: backup)
        try sync(ledger.oneReadingEach(items, pumpReadingAt: backup?.pumpReadingAt), &ledger, &site)
        return site.entries.keys.sorted().map { (Double($0) / 1000 - t0.timeIntervalSince1970) / 60 }
    }

    @Test func itFillsAGapAndNothingElse() throws {
        var ledger = SentLedger(site: "a"), site = FakeSite()
        // The same sensor, timed a little apart, with two readings the pump missed.
        let held = backup(0.5, 5.5, 10.5, 15.5, 20.5)
        let sent = try send([pump(0, 1), pump(5, 2), pump(20, 3)], held, &ledger, &site)
        #expect(sent == [0, 5, 10.5, 15.5, 20])
        #expect(try send([pump(0, 1), pump(5, 2), pump(20, 3)], held, &ledger, &site) == sent)
    }

    @Test func anotherSensorsReadingsBetweenThePumpsAreLeftOut() throws {
        var ledger = SentLedger(site: "a"), site = FakeSite()
        #expect(
            try send([pump(0, 1), pump(5, 2), pump(10, 3)], backup(2.5, 7.4, 12.5, 17.5), &ledger, &site)
                == [0, 5, 10, 17.5])
    }

    @Test func aPumpReadingThatComesLaterIsNotASecondOne() throws {
        var ledger = SentLedger(site: "a"), site = FakeSite()
        #expect(try send([pump(0, 1)], backup(5.5, 10.5), &ledger, &site) == [0, 5.5, 10.5])
        let late = [pump(0, 1), pump(5, 2), pump(10, 3), pump(15, 4)]
        #expect(try send(late, backup(5.5, 10.5), &ledger, &site) == [0, 5.5, 10.5, 15])
        // Nor once the backup is turned off, or its readings are gone from the phone.
        #expect(try send(late, nil, &ledger, &site) == [0, 5.5, 10.5, 15])
    }

    @Test func theSameBackupReadingUnderAnotherTimeIsNotASecondOne() throws {
        var ledger = SentLedger(site: "a"), site = FakeSite()
        #expect(try send([], backup(5, 5.1, 10), &ledger, &site) == [5, 10])
        #expect(try send([], backup(5.1, 10.2, 15), &ledger, &site) == [5, 10, 15])
    }

    @Test func thePumpsCurrentReadingCountsBeforeItsHistoryIsRead() throws {
        var ledger = SentLedger(site: "a"), site = FakeSite()
        #expect(try send([], backup(5, pumpReadingAt: 5.5), &ledger, &site).isEmpty)
    }

    @Test func itSaysWhereItCameFromAndKeepsTheSensorsArrow() throws {
        var arrows = ReadingArrows()
        arrows.note(.down, for: t0, now: minutes(1))
        let held = BackupGlucose(readings: [GlucoseReading(date: t0, mgdl: 39)], arrows: arrows)
        let items = builder().items(PumpRecords(), coverage: nil, backup: held)
        let sent = try object(try #require(items.first).body)
        #expect(sent["device"] as? String == "faBolus backup CGM" && sent["direction"] as? String == "SingleDown")
        #expect(sent["sgv"] as? Int == 39 && sent["identifier"] == nil)
        #expect(UploadBatch.batches(items).map(\.collection) == [.entries])
    }

    @Test func itNeedsItsOwnSwitchAndGlucose() {
        var choices = UploadChoices()
        choices.turnOn(.glucose, from: t0)
        #expect(builder(choices).items(PumpRecords(), coverage: nil, backup: backup(5)).isEmpty)
        choices.turnOn(.backupGlucose, from: minutes(4))
        #expect(builder(choices).items(PumpRecords(), coverage: nil, backup: backup(3, 5)).count == 1)
        choices.turnOff(.glucose)
        #expect(!choices.isOn(.backupGlucose))
    }
}
