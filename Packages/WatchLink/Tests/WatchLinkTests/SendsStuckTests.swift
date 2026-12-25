import RemoteProtocol
import Testing

@testable import WatchLink

/// Garmin's iOS SDK can stop completing sends for good after a Bluetooth drop during one, while the watch's own
/// messages still arrive. The link can't clear that, so it has to know it for what it is.
struct SendsStuckTests {
    /// The watch polls and the transport never answers a send, for `seconds`. Probes are answered, as they are
    /// on a stuck SDK.
    private func silence(_ h: inout Harness, for seconds: Double, heard: Bool = true) {
        var elapsed = 0.0
        while elapsed < seconds {
            let from = h.effects.count
            if heard { h.send(.received(Fixture.poll(revision: Fixture.config.revision))) }
            h.send(.setStatus(Fixture.status(GoldenFixtures.now + Int(elapsed))))
            h.advance(15)
            for case .probeAppStatus(let probe) in h.effects[from...] {
                h.send(.appStatus(installed: true, probe: probe))
            }
            elapsed += 15
        }
    }

    @Test func sendsNeverCompletingWhileTheWatchIsHeardAreStuck() {
        var h = Harness.ready()
        silence(&h, for: 45)
        #expect(!h.state.sendsStuck, "one stall is a stall")
        silence(&h, for: 300)
        #expect(h.state.sendsStuck)
        #expect(h.state.telemetry.reregistrations >= 1, "registering again was tried")
        // A connection that comes and goes doesn't clear it, as it doesn't clear the SDK.
        h.send(.deviceStatus(.notConnected))
        h.send(.deviceStatus(.connected))
        #expect(h.state.sendsStuck)
    }

    /// A watch out of reach whose SDK status still says connected: nothing completes, and nothing is heard.
    @Test func aWatchNotHeardFromIsntStuck() {
        var h = Harness.ready()
        h.send(.received(Fixture.poll(revision: Fixture.config.revision)))
        h.deliverAll()
        silence(&h, for: 900, heard: false)
        #expect(h.state.telemetry.stalls >= 5)
        #expect(!h.state.sendsStuck)
        // It comes back and says so: the sends before that don't count, and the next one arrives.
        h.send(.received(Fixture.poll(revision: Fixture.config.revision)))
        #expect(!h.state.sendsStuck)
        h.advance(60)
        h.deliverAll()
        #expect(!h.state.sendsStuck)
    }

    /// A slow transport completes each send after it was given up on: it isn't stuck.
    @Test func lateCompletionsArentStuck() {
        var h = Harness.ready()
        for i in 0..<20 {
            h.send(.received(Fixture.poll(revision: Fixture.config.revision)))
            h.send(.setStatus(Fixture.status(GoldenFixtures.now + i)))
            let send = h.inFlight
            h.advance(15)
            if let send { h.send(.sendCompleted(send: send, .delivered)) }
            h.advance(15)
            #expect(!h.state.sendsStuck)
        }
        #expect(h.state.telemetry.lateCompletions >= 5)
    }

    /// Any completion ends it, a failure or a late one too: the SDK answers again.
    @Test(arguments: [WatchSendResult.delivered, .transientFailure("timeout")])
    func anyCompletionEndsIt(_ result: WatchSendResult) throws {
        var h = Harness.ready()
        silence(&h, for: 400)
        #expect(h.state.sendsStuck)
        let send = try #require(h.state.stalled.last?.send)
        h.send(.sendCompleted(send: send, result))
        #expect(!h.state.sendsStuck)
    }

    @Test func anotherWatchStartsAfresh() {
        var h = Harness.ready()
        silence(&h, for: 400)
        h.send(.paired(false))
        #expect(!h.state.sendsStuck)
    }

    /// A connection lost while a send is going is counted, with what was going; one lost with none isn't.
    @Test func aDropDuringASendIsCounted() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now)))
        #expect(h.state.inFlight != nil)
        let item = h.state.inFlight?.item.kind ?? ""
        h.advance(3)
        h.send(.deviceStatus(.notConnected))
        h.send(.deviceStatus(.notFound))
        #expect(h.state.telemetry.dropsDuringSend == 1)
        #expect(h.state.telemetry.lastDropDuringSend == "\(item), 3 s in")
    }
}
