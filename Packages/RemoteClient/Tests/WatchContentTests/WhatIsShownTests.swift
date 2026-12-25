import Foundation
import RemoteContent
import RemoteProtocol
import StatusContent
import Testing
import faBolusCore

@testable import RemoteClient
@testable import WatchContent

/// What the watch shows of a value as it ages, and of a request.
@MainActor
@Suite struct WhatIsShownTests {
    private let measured = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(hideAfter: TimeInterval? = 1800, outOfRange: GlucoseOutOfRange? = nil) -> StatusSnapshot {
        StatusSnapshot(
            glucose: Observed(
                PumpGlucose(mgdl: 200, trend: .up, outOfRange: outOfRange), measuredAt: measured, receivedAt: measured),
            publishedAt: measured,
            freshness: FreshnessThresholds(glucoseStaleAfter: 360, glucoseHideAfter: hideAfter))
    }

    /// Current in its color with its arrow, then grey with only its age, then gone, by its own time alone.
    @Test func aReadingAgesByItself() {
        let snapshot = snapshot()
        let current = GlucoseFace(snapshot, at: measured.addingTimeInterval(300))
        #expect(current.text == "200" && current.range == .high && current.trend == .up && !current.isOld)
        let old = GlucoseFace(snapshot, at: measured.addingTimeInterval(400))
        #expect(old.text == "200" && old.range == nil && old.trend == nil && old.isOld)
        #expect(old.spoken(measured.addingTimeInterval(400)) == "Old glucose 200, 6 min ago")
        let gone = GlucoseFace(snapshot, at: measured.addingTimeInterval(1900))
        #expect(gone == .none && gone.spoken(measured) == "Glucose not known")
        #expect(GlucoseFace(nil, at: measured) == .none)
    }

    /// Drawn ahead of time, the watch face changes at the moments the reading does, and at no others.
    @Test(arguments: [1800.0, nil, 0]) func theFaceAgesByItself(hideAfter: TimeInterval?) {
        let snapshot = snapshot(hideAfter: hideAfter)
        let dates = FaceTimeline.dates(snapshot, now: measured)
        #expect(dates.first == measured && dates == dates.sorted())
        let faces = dates.map { GlucoseFace(snapshot, at: $0) }
        #expect(
            faces.map(\.isOld)
                == (hideAfter == 0 ? [false, false] : hideAfter == nil ? [false, true] : [false, true, false]))
        #expect(faces.last?.text == (hideAfter == nil ? "200" : "--"))
        for (at, face) in zip(dates, faces).dropFirst() {
            #expect(face != GlucoseFace(snapshot, at: at.addingTimeInterval(-2)), "it changes just then")
        }
        #expect(FaceTimeline.dates(nil, now: measured) == [measured])
    }

    @Test func aPumpValueGoesOnceItIsOld() {
        var snapshot = snapshot()
        snapshot.insulinOnBoard = Observed(1.25, measuredAt: measured, receivedAt: measured)
        snapshot.reservoirUnits = Observed(80, measuredAt: measured, receivedAt: measured)
        #expect(FaceValue.activeInsulin.text(snapshot, at: measured) == "1.25 U")
        #expect(FaceValue.activeInsulin.number(snapshot, at: measured) == "1.25")
        let later = measured.addingTimeInterval(3600)
        for value in FaceValue.allCases { #expect(value.text(snapshot, at: later) == "--") }
        #expect(FaceTimeline.dates(snapshot, now: measured).contains(measured.addingTimeInterval(301)))
    }

    /// The face is drawn again for a new reading at once, and for the rest at most once a minute.
    @Test func whenTheFaceIsDue() {
        let first = snapshot()
        #expect(FaceTimeline.isDue(first, after: nil, now: measured))
        var next = first
        next.insulinOnBoard = Observed(1, measuredAt: measured, receivedAt: measured)
        #expect(!FaceTimeline.isDue(next, after: (first, measured), now: measured.addingTimeInterval(30)))
        #expect(FaceTimeline.isDue(next, after: (first, measured), now: measured.addingTimeInterval(60)))
        #expect(!FaceTimeline.isDue(first, after: (first, measured), now: measured.addingTimeInterval(60)))
        let at = measured.addingTimeInterval(300)
        next.glucose = Observed(PumpGlucose(mgdl: 200, trend: .up), measuredAt: at, receivedAt: at)
        #expect(FaceTimeline.isDue(next, after: (first, measured), now: measured.addingTimeInterval(301)))
    }

    @Test func aReadingPastTheSensorIsSaidAsThat() {
        #expect(GlucoseFace(snapshot(outOfRange: .high), at: measured).text == "HIGH")
    }

    /// A screen drawn while the app isn't running ages its values by the moment it is drawn for.
    @Test func factsAtALaterMoment() throws {
        let watch = Watch()
        let later = watch.client.now.date.addingTimeInterval(400)
        #expect(!watch.client.facts.glucoseIsStale && watch.client.facts(at: later).glucoseIsStale)
        #expect(GlucoseFace(watch.client.facts(at: later).snapshot(), at: later).isOld)
        #expect(watch.client.facts(at: .distantPast).now == watch.client.now, "never earlier than now")
    }

    @Test func theLineFollowsTheRequest() {
        let watch = Watch()
        #expect(WatchWords.line(watch.client) == nil)
        watch.send()
        #expect(WatchWords.line(watch.client)?.text == "Sending 3.00 U")
        watch.outcome(.received)
        #expect(WatchWords.line(watch.client)?.text == "Starting 3.00 U")
        watch.outcome(.delivering)
        #expect(WatchWords.line(watch.client)?.text == "Delivering 3.00 U")
        watch.outcome(.delivered, delivered: 3000)
        #expect(WatchWords.line(watch.client) == .init(text: "Delivered 3.00 U", tone: .done))
        watch.pass(61)
        #expect(WatchWords.line(watch.client) == nil)
    }

    @Test(arguments: [
        (OutcomeToken.failed, [ConfirmationToken](), "Not delivered"), (.refused, [], "Pump refused"),
        (.unknown, [], "Outcome unknown"), (.failed, [.lowInsulin], "iPhone asks to confirm")
    ])
    func theLineSaysHowItEnded(_ outcome: OutcomeToken, confirm: [ConfirmationToken], text: String) {
        let watch = Watch()
        watch.send()
        watch.outcome(outcome, message: "A long reason from the phone", confirm: confirm)
        #expect(WatchWords.line(watch.client)?.text == text)
    }

    /// A bolus from anywhere shows while the phone answers; long after it last did, the line doesn't claim it goes on.
    @Test func aBolusFromElsewhereShowsWhileItIsKnown() {
        let watch = Watch()
        watch.active = ActiveBolus(requestedMilliunits: 2000, deliveredMilliunits: nil, startedAt: watch.now)
        watch.status()
        #expect(WatchWords.line(watch.client)?.text == "Delivering 2.00 U")
        watch.pass(65, quiet: true)
        #expect(WatchWords.line(watch.client) == nil)
    }

    @Test func aSuspendedPumpSaysSoAndWhenThatIsOld() {
        let watch = Watch()
        #expect(WatchWords.suspended(watch.client.facts) == nil)
        watch.basal = .basalIQSuspended
        watch.status()
        #expect(WatchWords.suspended(watch.client.facts) == nil, "Basal-IQ's stop still takes a bolus")
        watch.basal = .suspended
        watch.status()
        #expect(WatchWords.suspended(watch.client.facts) == "Pump suspended")
        let later = watch.client.now.date.addingTimeInterval(16 * 60)
        #expect(WatchWords.suspended(watch.client.facts(at: later), short: true) == "Suspended (old)")
    }

    /// Off the plot a reading is drawn on its edge and marked, and a gap isn't joined.
    @Test func theChartsPoints() {
        let times = [0.0, 300, 600, 1500]
        let readings = zip(times, [30, 100, 450, 120]).map {
            StatusSnapshot.Point(t: measured.addingTimeInterval($0), mgdl: $1)
        }
        let points = PlotPoint.points(readings, in: 40...400)
        #expect(points.map(\.drawn) == [40, 100, 400, 120] && points.map(\.mgdl) == [30, 100, 450, 120])
        #expect(points.map(\.isOffPlot) == [true, false, true, false] && points.map(\.run) == [0, 0, 0, 1])
    }
}
