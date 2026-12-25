import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

/// The pump's arrows, and the readings they are sent with.
@Suite struct ArrowTests {
    private func arrows(_ trend: GlucoseTrend, at minute: Double) -> ReadingArrows {
        var arrows = ReadingArrows()
        arrows.note(trend, for: minutes(minute), now: minutes(minute + 1))
        return arrows
    }

    private func items(_ arrows: ReadingArrows = ReadingArrows(), minute: Double = 0) -> [UploadItem] {
        let reading = PumpRecords.Glucose(date: minutes(minute), mgdl: 100, record: record(1))
        return builder().items(PumpRecords(glucose: [reading]), coverage: nil, arrows: arrows)
    }

    @Test func eachArrowHasNightscoutsName() throws {
        let names: [GlucoseTrend: String] = [
            .upUp: "DoubleUp", .up: "SingleUp", .rising: "FortyFiveUp", .flat: "Flat", .falling: "FortyFiveDown",
            .down: "SingleDown", .downDown: "DoubleDown"
        ]
        for (trend, name) in names {
            #expect(try object(items(arrows(trend, at: 0))[0].body)["direction"] as? String == name)
        }
        #expect(try object(items()[0].body)["direction"] == nil)
    }

    @Test func anArrowGoesOnlyWithItsOwnReading() {
        let noted = arrows(.up, at: 10)
        // The same reading, placed a moment apart.
        for seconds in [-29.0, -1, 0, 1, 29] {
            #expect(noted.arrow(at: minutes(10).addingTimeInterval(seconds)) == .up)
        }
        for seconds in [-300.0, -30, 30, 300] {
            #expect(noted.arrow(at: minutes(10).addingTimeInterval(seconds)) == nil)
        }
    }

    @Test func theFirstArrowStaysAndALateOneMayBeTheNextReadings() {
        var noted = arrows(.up, at: 0)
        noted.note(.down, for: t0.addingTimeInterval(2), now: minutes(2))
        #expect(noted.arrow(at: t0) == .up)
        // The pump may have a newer reading by now, whose arrow this would be.
        noted.note(.down, for: minutes(5), now: minutes(9.6))
        // A reading from a time to come was placed wrong.
        noted.note(.down, for: minutes(20), now: minutes(10))
        #expect(noted == arrows(.up, at: 0))
        noted.note(.down, for: minutes(8 * 1440), now: minutes(8 * 1440 + 1))
        #expect(noted.arrow(at: t0) == nil && noted.arrow(at: minutes(8 * 1440)) == .down)
    }

    @Test func aLateArrowIsAddedOnceAndNeverTakenAway() throws {
        var ledger = SentLedger(site: "a"), site = FakeSite()
        try sync(items(), &ledger, &site)
        #expect(site.arrows.isEmpty)
        let noted = arrows(.falling, at: 0)
        try sync(items(noted), &ledger, &site)
        #expect(site.entries.count == 1 && Array(site.arrows.values) == ["FortyFiveDown"])
        #expect(try ledger.pending(items(noted)).isEmpty)
        // After a relaunch the arrow is no longer known, and another one changes nothing.
        #expect(try ledger.pending(items()).isEmpty)
        #expect(try ledger.pending(items(arrows(.up, at: 0))).isEmpty)
    }

    @Test func aReadingPlacedAtAnotherTimeIsNotSentForItsArrow() throws {
        var ledger = SentLedger(site: "a"), site = FakeSite()
        try sync(items(), &ledger, &site)
        #expect(try ledger.pending(items(arrows(.up, at: 0), minute: 0.01)).isEmpty)
    }

    @Test func aLedgerFromBeforeArrowsIsRead() throws {
        let name = items()[0].name
        let old = """
            {"site":"a","sent":{"\(name)":{"fingerprint":"0","date":\(t0.timeIntervalSinceReferenceDate)}}}
            """
        let ledger = try JSONDecoder().decode(SentLedger.self, from: Data(old.utf8))
        #expect(try ledger.pending(items()).isEmpty)
        #expect(try ledger.pending(items(arrows(.up, at: 0))).count == 1)
    }
}
