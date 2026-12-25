import Foundation
import Testing
import faBolusCore

@testable import StatusContent

@Suite struct LiveActivityContentTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func snapshot(
        mgdl: Int = 120, age: TimeInterval = 60, iobAge: TimeInterval? = 30, points: Int = 30
    ) -> StatusSnapshot {
        let reading = Observed(
            PumpGlucose(mgdl: mgdl, trend: .flat), measuredAt: now.addingTimeInterval(-age),
            receivedAt: now.addingTimeInterval(-age))
        let at = { (s: TimeInterval) in Observed(1.0, measuredAt: now.addingTimeInterval(-s), receivedAt: now) }
        return StatusSnapshot(
            glucose: reading, insulinOnBoard: iobAge.map(at),
            reservoirUnits: Observed(120, measuredAt: now, receivedAt: now),
            battery: Observed(PumpBattery(percent: 70, isCharging: true), measuredAt: now, receivedAt: now),
            basal: Observed(.active(unitsPerHour: 0.8), measuredAt: now, receivedAt: now),
            controlIQ: Observed(ControlIQStatus(isEnabled: true, activity: .sleep), measuredAt: now, receivedAt: now),
            lastBolus: at(1800), lastAutoCorrection: now.addingTimeInterval(-900), connected: true, publishedAt: now,
            recent: (0..<points).map { .init(t: now.addingTimeInterval(Double($0 - points) * 300), mgdl: 100 + $0) })
    }

    /// A new reading is a new update, with its own value and a stale date one window after it was measured.
    @Test func aGlucoseChangeMakesANewUpdate() {
        let layout = LiveActivityLayout()
        let first = LiveActivityContent.make(from: Self.snapshot(mgdl: 120), layout: layout, now: Self.now)
        let second = LiveActivityContent.make(
            from: Self.snapshot(mgdl: 150, age: 10, iobAge: nil), layout: layout, now: Self.now)
        #expect(first != second)
        #expect(second.snapshot.glucose?.value.mgdl == 150)
        #expect(second.staleDate(now: Self.now) == Self.now.addingTimeInterval(-10 + 360))
        #expect(second.snapshot.glucosePresentation(asOf: Self.now) == .current(PumpGlucose(mgdl: 150, trend: .flat)))
    }

    /// With no update after it, the same content reads stale once its glucose passes the window, and its
    /// stale date is that moment, so the system re-renders it as stale even though the app sent nothing.
    @Test func withNoFurtherUpdateTheContentGoesStale() {
        let content = LiveActivityContent.make(
            from: Self.snapshot(age: 60, iobAge: nil), layout: LiveActivityLayout(), now: Self.now)
        let staleAt = Self.now.addingTimeInterval(-60 + 360)
        #expect(content.staleDate(now: Self.now) == staleAt)
        let later = staleAt.addingTimeInterval(1)
        guard case .stale(let g, _) = content.snapshot.glucosePresentation(asOf: later) else {
            Issue.record("past the window the glucose must read stale")
            return
        }
        #expect(g.mgdl == 120)
    }

    /// A value whose window is shorter than glucose's (IOB) or the app going quiet makes the stale date
    /// earlier: the system's re-render then is the only one while the app isn't running, so nothing is
    /// shown current past its window.
    @Test func theStaleDateIsTheFirstValueToAgeOut() {
        let content = LiveActivityContent.make(
            from: Self.snapshot(age: 10, iobAge: 30), layout: LiveActivityLayout(), now: Self.now)
        #expect(content.staleDate(now: Self.now) == Self.now.addingTimeInterval(-30 + 300))
        #expect(content.snapshot.insulinOnBoardIfFresh(asOf: Self.now.addingTimeInterval(271)) == nil)
        let quiet = LiveActivityContent.make(
            from: StatusSnapshot(connected: true, publishedAt: Self.now), layout: LiveActivityLayout(), now: Self.now)
        #expect(quiet.staleDate(now: Self.now) == Self.now.addingTimeInterval(StatusSnapshot.publisherStaleAfter))
    }

    /// Content built from an already-stale reading draws the reading stale from the start, and its stale
    /// date is still the next value to age out (here IOB), so that one isn't shown current past its window.
    @Test func aStaleReadingIsStaleAtOnceAndTheOtherValuesStillAgeOut() throws {
        let content = LiveActivityContent.make(
            from: Self.snapshot(age: 900, iobAge: 30), layout: LiveActivityLayout(), now: Self.now)
        guard case .stale = content.snapshot.glucosePresentation(asOf: Self.now) else {
            Issue.record("an old reading must read stale at once")
            return
        }
        let staleDate = try #require(content.staleDate(now: Self.now))
        #expect(staleDate == Self.now.addingTimeInterval(-30 + 300))
        #expect(content.snapshot.insulinOnBoardIfFresh(asOf: staleDate.addingTimeInterval(1)) == nil)
    }

    /// The update keeps only the layout's window of points, every one of them, and stays under ActivityKit's
    /// size limit with every field filled.
    @Test(arguments: LiveActivityLayout.plotRangeOptions)
    func theUpdateHasEveryReadingUnderActivityKitsLimit(hours: Int) throws {
        var layout = LiveActivityLayout()
        layout.plotRangeHours = hours
        layout.fields = LiveActivityField.allCases
        var snapshot = Self.snapshot(points: 288)
        snapshot.plotFloorMgdl = 50
        snapshot.plotCeilingMgdl = 400
        let content = LiveActivityContent.make(from: snapshot, layout: layout, now: Self.now)
        #expect(content.snapshot.recent == Array(snapshot.recent.suffix(hours * 12)))
        let data = try JSONEncoder().encode(content)
        #expect(data.count < LiveActivityContent.sizeLimit, "encoded size \(data.count)")
        #expect(try JSONDecoder().decode(LiveActivityContent.self, from: data) == content)
    }

    /// Readings between whole seconds come back as they were sent, so an update compares equal after its trip.
    @Test func anUpdateComesBackAsItWasSent() throws {
        var snapshot = Self.snapshot(points: 0)
        for points in [[], [0.7], [0, 299.6, 600.2, 1500.9]] as [[TimeInterval]] {
            snapshot.recent = points.map { .init(t: Self.now.addingTimeInterval($0 - 3000), mgdl: 100 + Int($0)) }
            let content = LiveActivityContent.make(from: snapshot, layout: LiveActivityLayout(), now: Self.now)
            let back = try JSONDecoder().decode(LiveActivityContent.self, from: JSONEncoder().encode(content))
            #expect(back == content)
            #expect(back.snapshot.recent.map(\.mgdl) == snapshot.recent.map(\.mgdl))
            for (sent, kept) in zip(snapshot.recent, back.snapshot.recent) {
                #expect((0..<1).contains(sent.t.timeIntervalSince(kept.t)))
            }
        }
    }

    /// An update from before the curve was packed, still showing after the app was updated, keeps its points.
    @Test func anUpdateFromBeforeStillReads() throws {
        struct Before: Encodable {
            let snapshot: StatusSnapshot
            let layout: LiveActivityLayout
        }
        let before = Before(snapshot: Self.snapshot(points: 30), layout: LiveActivityLayout())
        let content = try JSONDecoder().decode(LiveActivityContent.self, from: JSONEncoder().encode(before))
        #expect(content == LiveActivityContent(snapshot: before.snapshot, layout: before.layout))
    }

    /// The last picture of a card the app ends carries no reading, value or button, and comes back as it was sent.
    @Test func aFinishedCardHasNothingLeftToGoOutOfDate() throws {
        let content = LiveActivityContent.make(from: Self.snapshot(), layout: LiveActivityLayout(), now: Self.now)
        #expect(!content.ended)
        let last = try JSONDecoder().decode(
            LiveActivityContent.self, from: JSONEncoder().encode(content.finished))
        #expect(last.ended)
        #expect(last.snapshot.glucose == nil && last.snapshot.recent.isEmpty)
        #expect(last.snapshot.insulinOnBoard == nil && last.snapshot.lastBolus == nil)
        #expect(last.panel == nil && last.alerts == nil)
        let again = try JSONDecoder().decode(LiveActivityContent.self, from: JSONEncoder().encode(content))
        #expect(!again.ended)
    }

    /// A bolus going keeps the card in use only while its read is recent, so an old one can't hold it for good.
    @Test func aCardIsBusyWhileABolusGoesOrAScreenIsUp() {
        var snapshot = Self.snapshot()
        #expect(!LiveActivityContent(snapshot: snapshot, layout: .init()).isBusy(now: Self.now))
        snapshot.connected = true
        snapshot.runningBolus = Observed(RunningBolus(units: 1), measuredAt: Self.now, receivedAt: Self.now)
        let bolusing = LiveActivityContent(snapshot: snapshot, layout: .init())
        #expect(bolusing.isBusy(now: Self.now))
        #expect(!bolusing.isBusy(now: Self.now.addingTimeInterval(3600)))
        let idle = LiveActivityPanel(screen: "a", view: .idle(.bolus))
        #expect(!LiveActivityContent(snapshot: Self.snapshot(), layout: .init(), panel: idle).isBusy(now: Self.now))
    }

    @Test func theThirtyMinuteChange() {
        let points = (0...6).map {
            StatusSnapshot.Point(t: Self.now.addingTimeInterval(Double($0 - 6) * 300), mgdl: 100 + $0 * 5)
        }
        #expect(LiveActivityMetrics.delta(points, now: Self.now) == 30)
        #expect(LiveActivityMetrics.deltaText(points, unit: .mgdl, now: Self.now) == "+30 30m")
        #expect(LiveActivityMetrics.delta(Array(points.prefix(1)), now: Self.now) == nil)
        #expect(LiveActivityMetrics.timeInRange([.init(t: Self.now, mgdl: 60), .init(t: Self.now, mgdl: 120)]) == 50)
    }

    /// What a step was drawn on tells the modes apart even at the same value, so a tap drawn in one mode never
    /// steps the other; a tap keeps it through the intent's text, and one encoded before it existed still reads.
    @Test func aTapCarriesWhatItWasDrawnOn() throws {
        let units = LiveActivityPanel.Entry(
            mode: .units, value: "0.00 U", canDecrease: false, canIncrease: true, canReview: false)
        var food = units
        food.mode = .food
        #expect(units.position != food.position)
        var stepped = units
        stepped.value = "0.05 U"
        #expect(units.position != stepped.position)
        let tap = LiveActivityTap(screen: "abc-1", action: .adjust(up: true, coarse: false), drawn: units.position)
        #expect(LiveActivityTap(encoded: tap.encoded) == tap)
        let older = try #require(LiveActivityTap(encoded: #"{"screen":"abc-1","action":{"close":{}}}"#))
        #expect(older.action == .close && older.drawn == nil)
    }

    /// The intents hand a tap to the app's handler with the intent's unlock, and say whether one took it: in
    /// a process with no handler (the widget extension) or for text that isn't a tap, nothing runs.
    @MainActor
    @Test func anIntentHandsItsTapToTheAppsHandler() async {
        let tap = LiveActivityTap(screen: "abc-1", action: .tap(1))
        LiveActivityActions.handler = nil
        #expect(await LiveActivityActions.run(tap.encoded, unlocked: true) == false)
        var received: [(LiveActivityTap, Bool)] = []
        LiveActivityActions.handler = { received.append(($0, $1)) }
        defer { LiveActivityActions.handler = nil }
        #expect(await LiveActivityActions.run(tap.encoded, unlocked: true))
        #expect(await LiveActivityActions.run("nonsense", unlocked: false) == false)
        #expect(received.count == 1 && received.first?.0 == tap && received.first?.1 == true)
    }
}
