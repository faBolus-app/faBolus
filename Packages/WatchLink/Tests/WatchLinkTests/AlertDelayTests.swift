import Foundation
import RemoteProtocol
import Testing

@testable import WatchLink

/// How long a new alert waits in the link, in the situations that used to hold it back.
@Suite struct AlertDelayTests {
    static let occlusion = Fixture.alert("pump.alarm.2")
    static let lowInsulin = Fixture.alert("pump.alert.0", severity: .warning)

    /// Moves time on until a status naming `id` is handed to the transport; `nil` if none is within `limit`.
    static func wait(for id: String, _ h: inout Harness, limit: Int = 120) -> Int? {
        for second in 0...limit {
            if sent(id, h) { return second }
            h.advance(1)
        }
        return nil
    }

    static func sent(_ id: String, _ h: Harness) -> Bool {
        h.transmitted.contains { statusAlerts($0).contains(id) }
    }

    static func statusAlerts(_ wire: WireValue) -> [String] {
        guard case .status(let s)? = OutboxTests.message(wire) else { return [] }
        return s.alerts.map(\.id)
    }

    /// A routine status stalled: the next routine one waits out the hold, a new alert doesn't.
    @Test func aNewAlertDoesntWaitOutAStalledSend() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 1)))
        h.advance(8)
        #expect(h.state.telemetry.stalls == 1)
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 9, alerts: [Self.occlusion])))
        #expect(Self.wait(for: Self.occlusion.id, &h) == 0)
    }

    /// Raised while the routine status in flight is going silent: it goes when the watchdog gives that one up.
    @Test func aNewAlertBehindASilentSendWaitsOnlyForTheWatchdog() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 1)))
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 2, alerts: [Self.occlusion])))
        #expect(Self.wait(for: Self.occlusion.id, &h) == 8)
    }

    /// A run of failures has backed the link off by half a minute when the alert comes.
    @Test func aNewAlertDoesntWaitOutABackoff() {
        var h = Harness.ready()
        for i in 0..<6 {
            h.send(.setStatus(Fixture.status(GoldenFixtures.now + i)))
            if h.inFlight == nil { h.advance((h.state.backoffUntil ?? h.now) - h.now) }
            if let send = h.inFlight { h.send(.sendCompleted(send: send, .transientFailure("busy"))) }
        }
        #expect((h.state.backoffUntil ?? 0) - h.now == 30)
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 60, alerts: [Self.occlusion])))
        #expect(Self.wait(for: Self.occlusion.id, &h) == 0)
    }

    /// The watch is busy for a minute: three tries were spent in six seconds and the alert was dropped until
    /// the watch's next poll, five minutes off with its app closed.
    @Test func anAlertOutlastsAWatchBusyForAMinute() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 1, alerts: [Self.occlusion])))
        let busyUntil = h.now + 60
        while h.now < busyUntil {
            if let send = h.inFlight { h.send(.sendCompleted(send: send, .transientFailure("busy"))) }
            h.advance(1)
        }
        for _ in 0..<60 where h.inFlight == nil { h.advance(1) }
        let send = h.inFlight ?? -1
        h.send(.sendCompleted(send: send, .delivered))
        #expect(h.state.telemetry.dropped == 0)
        #expect(h.transmitted.last.map(Self.statusAlerts) == [Self.occlusion.id])
        #expect(h.state.telemetry.delivered > 0 && h.state.queued.isEmpty)
    }

    /// Raised while the watch was out of reach: it goes before the config a reconnected watch is sent.
    @Test func aNewAlertGoesBeforeTheConfigOnAReconnect() {
        var h = Harness.ready()
        h.send(.deviceStatus(.notConnected))
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 1, alerts: [Self.occlusion])))
        h.send(.deviceStatus(.connected))
        h.send(.characteristicsDiscovered)
        h.deliverAll()
        #expect(h.transmittedKinds == ["status", "config"])
    }
}

/// Going ahead brings back none of what the holds prevent, and holds up nothing that matters more.
@Suite struct AlertPriorityTests {
    typealias Delay = AlertDelayTests

    /// Statuses carrying `id` handed to the transport so far.
    static func sends(of id: String, _ h: Harness) -> Int {
        h.transmitted.filter { Delay.statusAlerts($0).contains(id) }.count
    }

    /// A link whose routine status has just stalled, its hold running.
    static func stalled() -> Harness {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 1)))
        h.advance(8)
        h.effects = []
        return h
    }

    /// An outcome already waiting out the hold goes before the alert that ends it.
    @Test func aWaitingOutcomeGoesAheadOfTheAlert() {
        var h = Self.stalled()
        h.send(.sendResult(Fixture.outcome("r1", .delivered)))
        #expect(h.transmitted.isEmpty)
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion])))
        h.deliverAll()
        #expect(h.transmittedKinds == ["bolusOutcome", "status"])
    }

    /// Neither gets through: each went once, the outcome first, and the outcome isn't spent on the alert's wait.
    @Test func aSilentOutcomeGoesPastTheHoldOnce() {
        var h = Self.stalled()
        h.send(.sendResult(Fixture.outcome("r1", .delivered)))
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion])))
        h.advance(20)
        #expect(h.transmittedKinds == ["bolusOutcome", "status"])
        #expect(h.state.queued.contains(.outcome(requestId: "r1")))
    }

    /// The alert went past the hold and stalled too. An outcome that comes then waits no longer than it would
    /// have without the alert.
    @Test func anAlertThatStallsHoldsUpNoOutcome() {
        func outcomeWait(alert: Bool) -> LinkSeconds {
            var h = Self.stalled()
            if alert { h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion]))) }
            h.advance(10)
            h.send(.sendResult(Fixture.outcome("r1", .delivered)))
            let asked = h.now
            for _ in 0..<120 where !h.transmittedKinds.contains("bolusOutcome") { h.advance(1) }
            return h.now - asked
        }
        #expect(outcomeWait(alert: true) <= outcomeWait(alert: false))
    }

    /// The alert went past the hold and the watch was busy: its next try is spaced, and an outcome still waits only
    /// for what is left of the hold.
    @Test func anAlertThatFailsHoldsUpNoOutcome() {
        var h = Self.stalled()
        h.advance((h.state.stalledHoldUntil ?? h.now) - h.now - 0.5)
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion])))
        h.send(.sendCompleted(send: h.inFlight ?? -1, .transientFailure("busy")))
        #expect(h.inFlight == nil)
        h.send(.sendResult(Fixture.outcome("r1", .delivered)))
        h.advance(0.5)
        #expect(h.transmittedKinds == ["status", "bolusOutcome"])
    }

    /// Later statuses listing the same undelivered alert don't each go past the hold.
    @Test func theSameAlertGoesPastAHoldOnce() {
        var h = Self.stalled()
        for i in 0..<25 {
            h.send(.setStatus(Fixture.status(GoldenFixtures.now + i, alerts: [Delay.occlusion])))
            h.advance(1)
        }
        #expect(Self.sends(of: Delay.occlusion.id, h) == 1)
    }

    /// New alerts one after another on a transport that answers nothing: few sends are with it at once.
    @Test func aRunOfNewAlertsDoesntPileUp() {
        var h = Self.stalled()
        h.configuration.stallsBeforeReregister = .max
        for i in 0..<30 {
            h.send(.setStatus(Fixture.status(alerts: (0...i).map { Fixture.alert("a\($0)") })))
            h.advance(9)
            let withTransport = h.state.stalled.filter { $0.holdUntil > h.now }.count + (h.inFlight == nil ? 0 : 1)
            #expect(withTransport <= h.configuration.maxSendsWithTransport)
        }
    }

    /// A watch that answers nothing for an hour gets a bounded number of tries, as for any status.
    @Test func anAlertNeverDeliveredIsTriedABoundedNumberOfTimes() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion])))
        for _ in 0..<3600 {
            if let send = h.inFlight { h.send(.sendCompleted(send: send, .transientFailure("busy"))) }
            h.advance(1)
        }
        #expect(Self.sends(of: Delay.occlusion.id, h) == h.configuration.maxAlertAttempts)
        #expect(h.state.queued.isEmpty)
        #expect(h.state.alertsOnTheirWay().isEmpty)
    }

    /// One the watch only lists travels as any status does.
    @Test func aQuietAlertWaitsItsTurn() {
        var h = Self.stalled()
        h.send(.setStatus(Fixture.status(alerts: [Fixture.alert("quiet", .quiet)])))
        #expect(h.transmitted.isEmpty)
        #expect(h.state.telemetry.alertTimings.isEmpty)
    }

    /// An alert the watch has been given isn't new while it stands; cleared and raised again, it is.
    @Test func onlyANewAlertGoesAhead() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion])))
        h.deliverAll()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 1, alerts: [Delay.occlusion])))
        h.advance(8)
        h.effects = []
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 2, alerts: [Delay.occlusion])))
        #expect(h.transmitted.isEmpty)
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 3)))
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 4, alerts: [Delay.occlusion])))
        #expect(!h.transmitted.isEmpty)
        h.deliverAll()
        #expect(Self.sends(of: Delay.occlusion.id, h) == 1)
    }

    /// The watch announces an alert once until it sees it leave the list. One that cleared and came back while
    /// nothing reached the watch is shown gone first, then again, so it's announced again.
    @Test func anAlertRaisedAgainOutOfReachIsShownGoneFirst() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion, Delay.lowInsulin])))
        h.deliverAll()
        h.send(.deviceStatus(.notConnected))
        h.send(.setStatus(Fixture.status(alerts: [Delay.lowInsulin])))
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion, Delay.lowInsulin])))
        h.effects = []
        h.send(.deviceStatus(.connected))
        h.send(.characteristicsDiscovered)
        h.deliverAll()
        let lists = h.transmitted.filter { OutboxTests.message($0)?.kind == .status }.map(Delay.statusAlerts)
        #expect(lists == [[Delay.lowInsulin.id], [Delay.occlusion.id, Delay.lowInsulin.id]])
        #expect(h.state.queued.isEmpty)
    }

    /// The status showing it gone fails: that is bounded and spaced like any alert's tries.
    @Test func showingAnAlertGoneIsTriedABoundedNumberOfTimes() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion])))
        h.deliverAll()
        h.send(.deviceStatus(.notConnected))
        h.send(.setStatus(Fixture.status()))
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion])))
        h.send(.deviceStatus(.connected))
        h.effects = []
        h.send(.characteristicsDiscovered)
        for _ in 0..<3600 {
            if let send = h.inFlight { h.send(.sendCompleted(send: send, .transientFailure("busy"))) }
            h.advance(1)
        }
        #expect(h.transmittedKinds.filter { $0 == "status" }.count == h.configuration.maxAlertAttempts)
    }

    /// A late "delivered" for the status that brought the alert settles it: it isn't sent again.
    @Test func aLateDeliverySettlesTheAlert() {
        var h = Self.stalled()
        h.send(.setStatus(Fixture.status(alerts: [Delay.occlusion])))
        let send = h.inFlight ?? -1
        h.advance(12)
        #expect(!h.state.alertsOnTheirWay().isEmpty)
        h.send(.sendCompleted(send: send, .delivered))
        h.advance(300)
        #expect(Self.sends(of: Delay.occlusion.id, h) == 1)
        #expect(h.state.telemetry.alertTimings.last?.deliveredAt != nil)
    }

    /// Random faults with alerts coming and going: few sends are ever with the transport at once, no step
    /// leaves a deadline already due (the harness checks), and a watch that behaves again gets everything.
    @Test(arguments: 0..<40)
    func randomFaultsWithAlertsEndRecovered(_ seed: Int) {
        var rng = SeededRandom(seed: UInt64(seed + 1000))
        var h = Harness.ready()
        for step in 0..<400 {
            switch rng.next() % 9 {
            case 0, 1:
                let alerts = (0..<4).filter { _ in rng.next() % 2 == 0 }.map { Fixture.alert("a\($0)") }
                h.send(.setStatus(Fixture.status(GoldenFixtures.now + step, alerts: alerts)))
            case 2: h.send(.sendResult(Fixture.outcome("r\(rng.next() % 5)", .delivered)))
            case 3: if let s = h.inFlight { h.send(.sendCompleted(send: s, .transientFailure("busy"))) }
            case 4: if let s = h.inFlight, rng.next() % 3 == 0 { h.send(.sendCompleted(send: s, .delivered)) }
            case 5: h.send(.sendCompleted(send: h.state.nextSend - Int(rng.next() % 6), .delivered))
            case 6: h.send(.received(Fixture.poll(revision: Fixture.config.revision)))
            case 7:
                h.send(.deviceStatus(.notConnected))
                h.send(.characteristicsDiscovered)
            default: h.advance(Double(rng.next() % 30))
            }
            let held = h.state.stalled.filter { $0.holdUntil > h.now }.count
            #expect(held <= h.configuration.maxSendsWithTransport + 1, "seed \(seed) step \(step)")
        }
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 1000, alerts: [Delay.lowInsulin])))
        for _ in 0..<400 where !h.state.queued.isEmpty {
            if h.state.probeOutstanding { h.send(.appStatus(installed: true, probe: h.state.probe)) }
            if let s = h.inFlight { h.send(.sendCompleted(send: s, .delivered)) } else { h.advance(1) }
        }
        #expect(h.state.queued.isEmpty, "seed \(seed)")
        #expect(h.state.deliveredAlerts == [Delay.lowInsulin.id], "seed \(seed)")
    }
}

/// The alert times the diagnostics export shows.
@Suite struct AlertTimingTests {
    @Test func eachStepIsTimed() {
        var h = Harness.ready()
        h.send(.setStatus(Fixture.status(GoldenFixtures.now + 1)))
        h.now += 3
        let raised = h.now - 1
        h.send(.alertsRaised([AlertDelayTests.occlusion.id: 1]))
        h.send(.setStatus(Fixture.status(alerts: [AlertDelayTests.occlusion])))
        let handed = h.now
        h.now += 2
        h.deliverAll(limit: 1)
        let sent = h.now
        h.now += 1
        h.deliverAll()
        let timing = h.state.telemetry.alertTimings.last
        #expect(h.state.telemetry.alertTimings.count == 1)
        #expect(timing?.raisedAt == raised)
        #expect(timing?.handedAt == handed)
        #expect(timing?.waitedOn == "a send in flight for 3 s")
        #expect(timing?.sentAt == sent)
        #expect(timing?.deliveredAt == h.now)
        #expect(timing?.tries == 1)
        #expect(timing?.severity == .critical)
    }

    @Test func oneThatClearsFirstSaysSo() {
        var h = Harness.ready()
        h.send(.deviceStatus(.notConnected))
        h.send(.setStatus(Fixture.status(alerts: [AlertDelayTests.occlusion])))
        h.now += 5
        h.send(.setStatus(Fixture.status()))
        let timing = h.state.telemetry.alertTimings.last
        #expect(timing?.clearedAt == h.now && timing?.sentAt == nil)
        #expect(timing?.waitedOn == "the watch (notConnected)")
    }

    @Test func theLogIsBounded() {
        var h = Harness.ready()
        for i in 0..<60 {
            h.send(.setStatus(Fixture.status(alerts: [Fixture.alert("a\(i)")])))
            h.deliverAll()
        }
        #expect(h.state.telemetry.alertTimings.count == h.configuration.alertTimingLimit)
    }
}
