import RemoteProtocol
import Testing

@testable import WatchLink

/// The user paused the watch in the phone's settings: it gets no readings, alerts or history, whatever happens
/// meanwhile, and everything it asks for that has to be answered still is.
struct PauseTests {
    private func paused() -> Harness {
        var h = Harness.ready()
        h.send(.setPaused(true))
        h.effects = []
        return h
    }

    @Test func nothingItCouldShowGoesOut() {
        var h = paused()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 60)))
        h.send(.received(Fixture.poll(revision: Fixture.config.revision)))
        h.send(.deviceStatus(.notConnected))
        h.send(.deviceStatus(.connected))
        h.send(.characteristicsDiscovered)
        h.deliverAll()
        h.advance(600)
        h.deliverAll()
        #expect(!h.transmittedKinds.contains("status") && !h.transmittedKinds.contains("history"))
        #expect(!h.effects.contains { if case .host = $0 { true } else { false } }, "nor is the pump read for it")
        #expect(h.state.alertsOnTheirWay().isEmpty, "and iOS isn't asked for time to send any")
    }

    /// One already queued when the user paused it doesn't go either.
    @Test func whatWaitedIsDropped() {
        var h = Harness.ready()
        h.send(.deviceStatus(.notConnected))
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 60)))
        h.send(.setPaused(true))
        h.effects = []
        h.send(.deviceStatus(.connected))
        h.send(.characteristicsDiscovered)
        h.deliverAll()
        #expect(h.transmittedKinds == ["config"], "which says it can't bolus")
    }

    /// A send already with the transport that fails isn't tried again.
    @Test func aStatusOnItsWayIsNotResent() throws {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 60)))
        let send = try #require(h.inFlight)
        h.send(.setPaused(true))
        h.effects = []
        h.send(.sendCompleted(send: send, .transientFailure("lost")))
        h.advance(300)
        #expect(h.transmittedKinds.isEmpty)
    }

    @Test func itsCancelAndItsAnswersGoThrough() {
        var h = paused()
        h.send(.received(RemoteMessage.cancel(CancelPayload(requestId: "c1", bolusRequestId: "b1")).wire))
        #expect(
            h.effects.contains { if case .host(.cancel(let c)) = $0 { c.requestId == "c1" } else { false } })
        h.send(.sendResult(Fixture.outcome("b1", .stopped)))
        h.deliverAll()
        #expect(h.transmittedKinds == ["bolusOutcome"])
    }

    @Test func turnedOnAgainItGetsTheNewest() {
        var h = paused()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 60)))
        h.send(.setPaused(false))
        h.deliverAll()
        #expect(h.transmittedKinds == ["config", "status"])
        #expect(h.state.status?.sentAt == GoldenFixtures.now + 60)
        h.effects = []
        h.send(.setPaused(false))
        #expect(h.effects.isEmpty)
    }
}
