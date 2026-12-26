import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

/// Basal as stretches at one rate, sent only where the phone holds every record between a stretch's ends.
@Suite struct BasalTests {
    private func basal(
        _ changes: [DeliveryChange], _ coverage: UploadBuilder.Coverage?, _ choices: UploadChoices = everything()
    ) -> [NightscoutTreatment] {
        builder(choices).items(PumpRecords(deliveryChanges: changes), coverage: coverage).compactMap(\.treatment)
    }

    @Test func eachStretchRunsToTheNextChangeAndTheLastRunsOn() {
        // t0 is on a five-minute mark.
        let sent = basal([rate(0.8, at: 0, 1), rate(1.2, at: 30, 5)], held(1...9, syncedAt: 47))
        #expect(sent.map(\.absolute) == [0.8, 1.2])
        #expect(sent[0].duration == 30)
        // Synced at 47: the mark is at 45, and the end 10 minutes on from it.
        #expect(sent[1].duration == 25)
    }

    @Test func theRunningRatesEndStaysAheadOfTheSyncAndMovesOnlyEveryFiveMinutes() {
        var ends: Set<Date> = []
        for second in stride(from: 0.0, to: 900, by: 7) {
            let synced = t0.addingTimeInterval(second), end = UploadBuilder.runningEnd(syncedAt: synced)
            let ahead = end.timeIntervalSince(synced)
            #expect(ahead > UploadBuilder.runningLead / 2 && ahead <= UploadBuilder.runningLead)
            ends.insert(end)
        }
        #expect(ends.count == 3)
    }

    @Test func aStopIsZeroUntilTheResumeAndTheRateComesBack() {
        let sent = basal(
            [
                rate(0.8, at: 0, 1),
                DeliveryChange(date: minutes(10), kind: .suspended, stopReason: .predictedLow, record: record(2)),
                DeliveryChange(date: minutes(25), kind: .resumed, record: record(3)), rate(1, at: 40, 4)
            ], held(1...4, syncedAt: 41))
        #expect(sent.map(\.absolute) == [0.8, 0, 0.8, 1])
        #expect(sent.prefix(3).map(\.duration) == [10, 15, 15])
        #expect(sent.map(\.reason) == [nil, "Insulin stopped", nil, nil])
        #expect(sent.map(\.stopReason) == [nil, "predictedLow", nil, nil])
    }

    /// The rate can stay the same while who sets it changes.
    @Test func eachStretchSaysWhoSetItsRate() {
        func set(_ source: DeliveryChange.Source, at minute: Double, _ sequence: UInt32) -> DeliveryChange {
            DeliveryChange(
                date: minutes(minute), kind: .basalRate, unitsPerHour: 0.8, source: source, record: record(sequence))
        }
        let sent = basal(
            [
                set(.profile, at: 0, 1), set(.controlIQ, at: 30, 2), set(.tempRate, at: 60, 3),
                set(.tempRateWithControlIQ, at: 90, 4),
                DeliveryChange(date: minutes(100), kind: .suspended, record: record(5))
            ], held(1...5, syncedAt: 110))
        #expect(sent.map(\.rateSource) == ["profile", "controlIQ", "tempRate", "tempRateWithControlIQ", nil])
        #expect(sent.map(\.automatic) == [false, true, false, true, nil])
        #expect(sent.prefix(4).map(\.duration) == [30, 30, 30, 10])
    }

    /// A Basal Rate Change record doesn't say who; the Basal Delivery record after it does.
    @Test func aRateChangeTakesItsSourceFromTheDeliveryRecordAfterIt() {
        func sources(_ gap: Double, _ units: Double) -> [String?] {
            let said = DeliveryChange(
                date: minutes(gap), kind: .basalRate, unitsPerHour: units, source: .controlIQ, record: record(2))
            return basal([rate(0.8, at: 0, 1), said], held(1...2, syncedAt: gap + 1)).map(\.rateSource)
        }
        #expect(sources(3, 0.8) == ["controlIQ", "controlIQ"])
        // Another rate, or too long after, is no word on this one.
        #expect(sources(3, 0.9) == [nil, "controlIQ"] && sources(20, 0.8) == [nil, "controlIQ"])
    }

    /// One kept before the source was, between two that say.
    @Test func aRateThatGoesOnKeepsWhoSetIt() {
        func said(_ source: DeliveryChange.Source, at minute: Double, _ sequence: UInt32) -> DeliveryChange {
            DeliveryChange(
                date: minutes(minute), kind: .basalRate, unitsPerHour: 0.8, source: source, record: record(sequence))
        }
        let sent = basal(
            [
                said(.controlIQ, at: 0, 1), rate(0.8, at: 60, 2), rate(0.8, at: 120, 3), rate(0.9, at: 180, 4),
                said(.profile, at: 240, 5)
            ], held(1...5, syncedAt: 250))
        #expect(sent.map(\.rateSource) == ["controlIQ", "controlIQ", "controlIQ", nil, "profile"])
    }

    @Test func aStopIsNobodysRate() {
        let after = DeliveryChange(
            date: minutes(3), kind: .basalRate, unitsPerHour: 0, source: .controlIQ, record: record(4))
        let sent = basal(
            [
                rate(0.8, at: -60, 1), DeliveryChange(date: t0, kind: .suspended, record: record(2)),
                DeliveryChange(date: minutes(3), kind: .resumed, record: record(3)), after
            ], held(1...4, syncedAt: 5))
        #expect(sent.map(\.reason) == [nil, "Insulin stopped", nil])
        #expect(sent.map(\.rateSource) == [nil, nil, "controlIQ"] && sent[1].automatic == nil)
    }

    /// Control-IQ may command no basal: that isn't insulin stopped.
    @Test func aRateOfZeroIsSentWithoutCallingItStopped() {
        let sent = basal([rate(0, at: 0, 1), rate(1, at: 5, 2)], held(1...2, syncedAt: 6))
        #expect(sent[0].absolute == 0 && sent[0].duration == 5 && sent[0].reason == nil)
    }

    @Test func aStretchWithRecordsMissingInItIsntSentUntilTheyArrive() {
        let old = rate(0.8, at: 0, 1), new = rate(1.4, at: 480, 100)
        let before = basal([old, new], held(1...1, 90...110, syncedAt: 481))
        #expect(before.map(\.absolute) == [1.4])
        // The page between arrives, with a change in it: the first stretch ends there, not at the last one.
        let after = basal([old, rate(0.5, at: 60, 20), new], held(1...110, syncedAt: 481))
        #expect(after.map(\.absolute) == [0.8, 0.5, 1.4])
        #expect(after.prefix(2).map(\.duration) == [60, 420])
        #expect(after[2].identifier == before[0].identifier)
    }

    @Test func aRunningRateIsntCarriedPastARecordNotYetHeld() {
        // The newest page is held, but not the ones between it and the last change known.
        #expect(basal([rate(0.8, at: 0, 1)], held(1...1, 90...110, syncedAt: 481)).isEmpty)
    }

    /// A change stored before records were kept ends the rate before it, and isn't sent.
    @Test func aChangeWithNoRecordEndsAStretchAndIsNeverSent() {
        let unknown = DeliveryChange(date: minutes(20), kind: .basalRate, unitsPerHour: 2)
        #expect(
            basal([rate(0.8, at: 0, 1), unknown, rate(1, at: 60, 9)], held(1...9, syncedAt: 61)).map(\.absolute) == [1])
    }

    /// The site's record of a rate that ran all morning isn't cut to the time since the switch was used.
    @Test func turningBasalOffAndOnKeepsWhatTheSiteHas() throws {
        func items(from minute: Double, syncedAt: Double, _ ledger: SentLedger) -> [UploadItem] {
            var choices = UploadChoices()
            choices.turnOn(.basal, from: minutes(minute))
            return builder(choices).items(
                PumpRecords(deliveryChanges: [rate(0.8, at: 0, 1)]), coverage: held(1...2, syncedAt: syncedAt),
                sentAt: ledger.date(of:))
        }
        var ledger = SentLedger(site: "a"), site = FakeSite()
        try sync(items(from: 0, syncedAt: 300, ledger), &ledger, &site)
        let again = items(from: 301, syncedAt: 330, ledger)
        #expect(again.map(\.date) == [minutes(0)] && again.first?.treatment?.duration == 340)
        // A site that has none of it gets it from the switch on.
        #expect(items(from: 301, syncedAt: 330, SentLedger(site: "b")).map(\.date) == [minutes(301)])
    }

    @Test func aRateAlreadyRunningWhenTurnedOnIsSentFromThen() {
        let sent = basal(
            [rate(0.8, at: 0, 1), rate(1, at: 60, 2)], held(1...2, syncedAt: 61), everything(from: minutes(45)))
        #expect(sent.first?.createdAt == minutes(45) && sent.first?.duration == 15)
    }

    @Test func anotherPumpsChangesAndNoCoverageSendNothing() {
        let other = DeliveryChange(
            date: t0, kind: .basalRate, unitsPerHour: 1, record: record(1, pump: pumpB))
        #expect(basal([other], held(1...9, syncedAt: 5)).isEmpty)
        #expect(basal([rate(1, at: 0, 1)], nil).isEmpty)
    }
}
