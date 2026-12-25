import RemoteProtocol
import Testing

@testable import WatchLink

/// Garmin's iOS SDK can stop sending for good when Bluetooth drops during a send, so its link sends less, and least when
/// the watch has only just come back.
struct GarminPacingTests {
    private func ready() -> Harness {
        var h = Harness()
        h.configuration = .garmin
        h.send(.setConfig(Fixture.config))
        h.send(.setStatus(Fixture.status()))
        h.send(.paired(true))
        h.send(.deviceStatus(.connected))
        h.send(.characteristicsDiscovered)
        h.deliverAll()
        h.advance(60)
        h.effects = []
        return h
    }

    private func reconnect(_ h: inout Harness) {
        h.send(.deviceStatus(.notConnected))
        h.send(.deviceStatus(.connected))
        h.send(.characteristicsDiscovered)
    }

    /// A status with newer readings of the pump only: its active insulin, and the same glucose placed a little apart.
    private func reading(_ milliunits: Int, at: Int) -> StatusPayload {
        var s = Fixture.status(at)
        s.insulinOnBoardMilliunits = Timed(milliunits, at: at)
        s.glucose?.at += at - GoldenFixtures.now
        return s
    }

    private var history: HistoryPayload {
        points(25)
    }

    private func points(_ count: Int) -> HistoryPayload {
        .newest(
            (0..<count).map { .init(at: GoldenFixtures.now - $0 * 300, mgdl: 100) }, sentAt: GoldenFixtures.now)
    }

    // MARK: The config

    @Test func aConfigTheWatchHoldsIsntSentAgainOnEachConnection() {
        var h = ready()
        reconnect(&h)
        h.deliverAll()
        #expect(h.transmittedKinds == ["status"])
    }

    /// The watch lost it, or runs an update that reads it afresh: its poll names another, or none.
    @Test func aConfigTheWatchSaysItLacksIsSent() {
        var h = ready()
        h.send(.received(Fixture.poll(revision: nil)))
        h.deliverAll()
        #expect(h.transmittedKinds.contains("config"))
    }

    @Test func aConfigNeverDeliveredGoesOnTheNextConnection() {
        var h = Harness()
        h.configuration = .garmin
        h.send(.setConfig(Fixture.config))
        h.send(.setStatus(Fixture.status()))
        h.send(.paired(true))
        h.send(.deviceStatus(.connected))
        h.send(.characteristicsDiscovered)
        #expect(h.transmittedKinds == ["config"])
        h.send(.sendCompleted(send: h.inFlight ?? 0, .transientFailure("gone")))
        h.effects = []
        reconnect(&h)
        h.deliverAll()
        #expect(h.transmittedKinds.contains("config"))
    }

    // MARK: The chart

    @Test func theChartWaitsForTheConnectionToSettle() {
        var h = ready()
        reconnect(&h)
        h.deliverAll()
        h.effects = []
        h.send(.setHistory(history))
        h.advance(19)
        #expect(h.transmittedKinds.isEmpty)
        h.advance(2)
        #expect(h.transmittedKinds == ["history"])
    }

    /// What was missed in a couple of hours is a small message, so it doesn't wait.
    @Test func aFewMissedReadingsGoAtOnce() {
        var h = ready()
        reconnect(&h)
        h.deliverAll()
        h.effects = []
        h.send(.setHistory(points(24)))
        #expect(h.transmittedKinds == ["history"])
    }

    @Test func onASettledConnectionTheChartGoesAtOnce() {
        var h = ready()
        h.send(.setHistory(history))
        #expect(h.transmittedKinds == ["history"])
    }

    /// A connection that never holds still gets it before the watch says the phone can't hear it.
    @Test func theChartWaitsNoLongerThanTheWatchDoes() {
        var h = ready()
        reconnect(&h)
        h.deliverAll()
        h.send(.setHistory(history))
        h.effects = []
        for _ in 0..<4 {
            h.advance(9)
            reconnect(&h)
            h.deliverAll()
        }
        #expect(h.transmittedKinds.contains("history"))
    }

    // MARK: Statuses

    /// A round of pump reads, each a status of its own, goes as the first and then the newest.
    @Test func newerReadingsAloneAreSpacedOut() {
        var h = ready()
        for i in 1...5 {
            h.send(.setStatus(reading(100 + i, at: GoldenFixtures.now + i)))
            h.deliverAll()
            h.advance(1)
        }
        #expect(h.transmittedKinds == ["status"])
        h.advance(10)
        #expect(h.transmittedKinds == ["status", "status"])
        guard case .message(.status(let last)) = RemoteMessage.receive(h.transmitted[1]) else {
            Issue.record("not a status")
            return
        }
        #expect(last.insulinOnBoardMilliunits?.value == 105)
    }

    @Test func aPollIsAnsweredAtOnce() {
        var h = ready()
        h.send(.setStatus(reading(101, at: GoldenFixtures.now + 1)))
        h.deliverAll()
        h.send(.setStatus(reading(102, at: GoldenFixtures.now + 2)))
        #expect(h.transmittedKinds == ["status"])
        h.send(.received(Fixture.poll(revision: Fixture.config.revision)))
        #expect(h.transmittedKinds == ["status", "status"])
    }

    /// The bolus screen asks for fresh values, and gets each as the phone reads it.
    @Test func freshValuesTheWatchAskedForDontWait() {
        var h = ready()
        h.send(
            .received(
                RemoteMessage.poll(
                    PollPayload(
                        configRevision: Fixture.config.revision, awaitingRequestId: nil, wantsHistory: false,
                        freshGlucose: true, appVersion: "0.4.0")
                ).wire))
        h.deliverAll()
        for i in 1...3 {
            h.advance(1)
            h.send(.setStatus(reading(100 + i, at: GoldenFixtures.now + i)))
            h.deliverAll()
        }
        #expect(h.transmittedKinds == Array(repeating: "status", count: 4))
        h.advance(60)
        h.effects = []
        for i in 4...6 {
            h.send(.setStatus(reading(100 + i, at: GoldenFixtures.now + i)))
            h.deliverAll()
        }
        #expect(h.transmittedKinds == ["status"], "and after a while they wait again")
    }

    /// A poll that comes while a status is going is answered as that one lands, newer readings since or not.
    @Test func aPollDuringASendIsStillAnsweredAtOnce() {
        var h = ready()
        h.send(.setStatus(reading(101, at: GoldenFixtures.now + 1)))
        h.send(.received(Fixture.poll(revision: Fixture.config.revision)))
        h.send(.setStatus(reading(102, at: GoldenFixtures.now + 2)))
        h.deliverAll()
        #expect(h.transmittedKinds == ["status", "status"])
    }

    /// Anything but a newer reading goes at once, with a routine one waiting or not.
    @Test func newsNeverWaits() {
        var changes: [(String, StatusPayload)] = []
        func change(_ name: String, _ edit: (inout StatusPayload) -> Void) {
            var s = reading(103, at: GoldenFixtures.now + 3)
            edit(&s)
            changes.append((name, s))
        }
        change("alert") { $0.alerts = GoldenFixtures.status.alerts }
        change("block") { $0.bolusBlock = .pumpNotConnected }
        change("link") { $0.pumpLink = .disconnected }
        change("insulin stopped") { $0.basal = Timed(.suspended, at: GoldenFixtures.now + 3) }
        change("last bolus") { $0.lastBolusMilliunits = Timed(1500, at: GoldenFixtures.now + 3) }
        change("no glucose") { $0.glucose = nil }
        change("new glucose") { $0.glucose = Timed(GlucoseReading(mgdl: 99, trend: nil, backup: false), at: $0.sentAt) }
        change("same value, next reading") { $0.glucose?.at += 300 }
        change("limit") { $0.remoteLimitMilliunits = 1000 }
        for (name, news) in changes {
            var h = ready()
            h.send(.setStatus(reading(101, at: GoldenFixtures.now + 1)))
            h.deliverAll()
            h.send(.setStatus(reading(102, at: GoldenFixtures.now + 2)))
            #expect(h.transmittedKinds == ["status"], "\(name)")
            h.send(.setStatus(news))
            #expect(h.transmittedKinds == ["status", "status"], "\(name)")
        }
    }

    @Test func aResultNeverWaitsForAStatusOrTheChart() {
        var h = ready()
        reconnect(&h)
        h.deliverAll()
        h.send(.setHistory(history))
        h.send(.setStatus(reading(102, at: GoldenFixtures.now + 2)))
        h.effects = []
        h.send(.sendResult(Fixture.outcome("r1", .delivered)))
        #expect(h.transmittedKinds == ["bolusOutcome"])
    }

    /// A Mac's link has no such trouble, and keeps its pace.
    @Test func thePlainLinkIsUnchanged() {
        var h = Harness.ready()
        reconnect(&h)
        h.send(.setHistory(history))
        h.deliverAll()
        #expect(h.transmittedKinds == ["config", "status", "history"])
    }
}
