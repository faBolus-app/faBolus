import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

/// What is sent after each change to the history, against a stand-in that keeps records as Nightscout does. The insulin
/// the site shows must always be the insulin the pump recorded, once.
@Suite struct ComparisonTests {
    private func bolus(
        _ units: Double, at minute: Double, _ sequence: UInt32, pump: UInt32 = pumpA, automatic: Bool? = false
    )
        -> PumpBolus
    {
        PumpBolus(
            date: minutes(minute), units: units, bolusId: Int(sequence),
            detail: automatic.map { BolusDetail(bolusId: Int(sequence), automatic: $0) },
            record: record(sequence, pump: pump))
    }

    private func reading(_ mgdl: Int, at minute: Double, _ sequence: UInt32) -> PumpRecords.Glucose {
        .init(date: minutes(minute), mgdl: mgdl, record: record(sequence))
    }

    /// The day's history in pages, as they might arrive.
    private var pages: [(PumpRecords, ClosedRange<UInt32>)] {
        [
            (
                PumpRecords(
                    glucose: [reading(100, at: 1, 1)], boluses: [bolus(1, at: 2, 3)],
                    deliveryChanges: [rate(0.8, at: 0, 2)]), 1...10
            ),
            (
                PumpRecords(
                    glucose: [reading(110, at: 31, 11)], boluses: [bolus(2, at: 32, 13)],
                    deliveryChanges: [DeliveryChange(date: minutes(30), kind: .suspended, record: record(12))]), 11...20
            ),
            (
                PumpRecords(
                    glucose: [reading(120, at: 61, 21)], boluses: [bolus(4, at: 62, 23)],
                    deliveryChanges: [
                        DeliveryChange(date: minutes(60), kind: .resumed, record: record(22)), rate(1.1, at: 70, 24)
                    ]), 21...30
            )
        ]
    }

    private func merged(_ parts: [(PumpRecords, ClosedRange<UInt32>)]) -> (PumpRecords, UploadBuilder.Coverage) {
        var all = PumpRecords()
        for (page, _) in parts {
            all.glucose += page.glucose
            all.boluses += page.boluses
            all.deliveryChanges += page.deliveryChanges
        }
        var ranges: [ClosedRange<UInt32>] = []
        for range in parts.map(\.1).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = ranges.last, last.upperBound + 1 == range.lowerBound {
                ranges[ranges.count - 1] = last.lowerBound...range.upperBound
            } else {
                ranges.append(range)
            }
        }
        return (all, .init(pump: pumpA, ranges: ranges, syncedAt: minutes(75)))
    }

    @Test func pagesInAnyOrderLeaveTheSameRecordsOnTheSite() throws {
        let (all, coverage) = merged(pages)
        var whole = FakeSite(), wholeLedger = SentLedger(site: "a")
        try sync(builder().items(all, coverage: coverage), &wholeLedger, &whole)
        #expect(whole.insulin == 7 && whole.entries.count == 3)
        for order in [[0, 1, 2], [2, 1, 0], [2, 0, 1], [1, 2, 0], [0, 2, 1], [1, 0, 2]] {
            var site = FakeSite(), ledger = SentLedger(site: "a")
            for count in 1...3 {
                let (some, coverage) = merged(order.prefix(count).map { pages[$0] })
                try sync(builder().items(some, coverage: coverage), &ledger, &site)
            }
            #expect(site.insulin == 7 && site.entries == whole.entries, "\(order)")
            #expect(NSDictionary(dictionary: site.treatments).isEqual(to: whole.treatments), "\(order)")
        }
    }

    @Test func nothingIsPendingOnceAccepted() throws {
        let (all, coverage) = merged(pages)
        let items = builder().items(all, coverage: coverage)
        var site = FakeSite(), ledger = SentLedger(site: "a")
        try sync(items, &ledger, &site)
        #expect(try ledger.pending(items).isEmpty)
        // And after the app is relaunched.
        let saved = try JSONDecoder().decode(SentLedger.self, from: JSONEncoder().encode(ledger))
        #expect(try saved.pending(items).isEmpty && saved == ledger)
    }

    /// The site saved a request whose answer was lost, or the app was killed before the ledger was saved.
    @Test func aRequestSentAgainAddsNothing() throws {
        let (all, coverage) = merged(pages)
        let items = builder().items(all, coverage: coverage)
        var site = FakeSite(), ledger = SentLedger(site: "a")
        for batch in UploadBatch.batches(try ledger.pending(items)) { try site.take(batch) }
        let count = site.treatments.count
        #expect(try ledger.pending(items).count == items.count)
        try sync(items, &ledger, &site)
        #expect(site.treatments.count == count && site.insulin == 7 && site.entries.count == 3)
    }

    @Test func aBolusSentBeforeItsAutomaticFlagIsCorrected() throws {
        var site = FakeSite(), ledger = SentLedger(site: "a")
        try sync(
            builder().items(PumpRecords(boluses: [bolus(1, at: 0, 1, automatic: nil)]), coverage: nil), &ledger, &site)
        #expect(site.treatments.values.first?["automatic"] == nil)
        let later = builder().items(PumpRecords(boluses: [bolus(1, at: 0, 1, automatic: true)]), coverage: nil)
        #expect(try ledger.pending(later).count == 1)
        try sync(later, &ledger, &site)
        #expect(site.treatments.values.first?["automatic"] as? Bool == true && site.insulin == 1)
    }

    /// Nightscout would take a reading at another time for a second one.
    @Test func aReadingSentIsNeverSentAgainEvenAtAnotherTime() throws {
        var site = FakeSite(), ledger = SentLedger(site: "a")
        try sync(builder().items(PumpRecords(glucose: [reading(100, at: 0, 1)]), coverage: nil), &ledger, &site)
        try sync(builder().items(PumpRecords(glucose: [reading(100, at: 0.005, 1)]), coverage: nil), &ledger, &site)
        #expect(site.entries.count == 1)
    }

    /// The earlier pump's boluses stay on the phone after another is paired.
    @Test func anotherPumpPairedSendsNothingOfTheFirstAgain() throws {
        var site = FakeSite(), ledger = SentLedger(site: "a")
        let first = bolus(1, at: 0, 5)
        try sync(builder().items(PumpRecords(boluses: [first]), coverage: nil), &ledger, &site)
        let both = builder().items(PumpRecords(boluses: [first, bolus(2, at: 30, 5, pump: pumpB)]), coverage: nil)
        #expect(try ledger.pending(both).count == 1)
        try sync(both, &ledger, &site)
        #expect(site.insulin == 3)
        // Pairing the first again reads the same records, which have the same names.
        try sync(builder().items(PumpRecords(boluses: [first]), coverage: nil), &ledger, &site)
        #expect(site.insulin == 3)
    }

    @Test func aRunningRateGrowsInPlace() throws {
        var site = FakeSite(), ledger = SentLedger(site: "a")
        let records = PumpRecords(deliveryChanges: [rate(0.8, at: 0, 1)])
        var sends = 0
        for minute in 1...30 {
            let items = builder().items(records, coverage: held(1...1, syncedAt: Double(minute)))
            sends += try ledger.pending(items).count
            try sync(items, &ledger, &site)
        }
        #expect(site.treatments.count == 1)
        #expect(sends == 7)
    }

    @Test func onlyWhatIsOnAndOnlyFromThenIsSent() {
        let (all, coverage) = merged(pages)
        #expect(builder(UploadChoices()).items(all, coverage: coverage).isEmpty)
        var choices = UploadChoices()
        choices.turnOn(.glucose, from: minutes(31))
        choices.turnOn(.glucose, from: t0)
        #expect(builder(choices).items(all, coverage: coverage).compactMap(\.entry?.mgdl) == [110, 120])
        choices.turnOff(.glucose)
        choices.turnOn(.bolusesAndCarbs, from: minutes(60))
        #expect(builder(choices).items(all, coverage: coverage).compactMap(\.treatment?.insulin) == [4])
    }

    @Test func choicesSurviveARelaunch() throws {
        let choices = everything(from: t0)
        #expect(try JSONDecoder().decode(UploadChoices.self, from: JSONEncoder().encode(choices)) == choices)
    }

    @Test func requestsAreBoundedAndKeepEachKindApart() throws {
        let records = PumpRecords(
            glucose: (0..<250).map { reading(100, at: Double($0), UInt32($0)) },
            boluses: (0..<101).map { bolus(1, at: Double($0), UInt32(1000 + $0)) })
        let batches = UploadBatch.batches(builder().items(records, coverage: nil))
        #expect(batches.map(\.items.count) == [100, 1, 100, 100, 50])
        #expect(batches.map(\.collection) == [.treatments, .treatments, .entries, .entries, .entries])
        #expect(UploadBatch.batches([]).isEmpty)
    }

    @Test func pruningForgetsOnlyWhatIsOlder() throws {
        let (all, coverage) = merged(pages)
        let items = builder().items(all, coverage: coverage)
        var ledger = SentLedger(site: "a")
        for batch in UploadBatch.batches(items) { try ledger.accepted(batch) }
        ledger.prune(before: minutes(60))
        #expect(try ledger.pending(items).allSatisfy { $0.date < minutes(60) })
        #expect(ledger.count == items.filter { $0.date >= minutes(60) }.count)
    }
}
