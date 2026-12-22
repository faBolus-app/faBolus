import Foundation
import Testing
import faBolusCore

@testable import Alerts

/// The conditions a reader outside the alert path is told: everything the engine tracks, whatever the
/// user's notification settings.
@Suite struct AlertConditionTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let lowInsulin = PumpAlert(id: 0, kind: .alert, title: "Low insulin")

    @Test func conditionsDoNotFollowTheNotificationSwitches() {
        var policy = AlertPolicy()
        for category in NotificationBroker.Category.allCases { policy.setOn(false, for: category) }
        var engine = AlertEngine(policy: policy)
        engine.handle(.launched(LedgerView(entries: [], unreadable: false), pumpPaired: true), now: t0)
        engine.handle(.pump(.alertsChanged([lowInsulin])), now: t0)
        engine.handle(.glucose(urgentLow: true, cgmLost: false), now: t0)
        engine.handle(.pump(.connectionUnstable), now: t0)
        #expect(engine.active(now: t0).allSatisfy { $0.category == .bolusReconciliation })
        #expect(
            engine.conditions == [
                .pumpAlert(lowInsulin), .urgentLowGlucose, .pumpUnreachable(since: t0), .pumpConnectionUnstable
            ])
    }

    @Test func reachingThePumpEndsUnreachable() {
        var engine = AlertEngine()
        engine.handle(.launched(LedgerView(entries: [], unreadable: false), pumpPaired: true), now: t0)
        #expect(engine.conditions == [.pumpUnreachable(since: t0)])
        engine.handle(.pump(.linkChanged(.connected)), now: t0 + 30)
        #expect(engine.conditions.isEmpty)
        // A disconnect the user asked for is not "unreachable".
        engine.handle(.pump(.disconnected(.requested)), now: t0 + 60)
        #expect(engine.conditions.isEmpty)
        engine.handle(.pump(.disconnected(.linkLost(code: nil))), now: t0 + 90)
        #expect(engine.conditions == [.pumpUnreachable(since: t0 + 90)])
    }

    @Test func anUnreadableRecordAndCgmLossAreConditions() {
        var engine = AlertEngine()
        engine.handle(.launched(LedgerView(entries: [], unreadable: true), pumpPaired: false), now: t0)
        engine.handle(.glucose(urgentLow: false, cgmLost: true), now: t0)
        #expect(engine.conditions == [.cgmDataLoss, .bolusRecordUnreadable])
    }

    /// When each notification began showing: a later snapshot keeps it, one that clears and comes back is new,
    /// and one showing before the app started has none.
    @Test func theSnapshotSaysWhenEachAlertWasRaised() async {
        let h = await Harness.launch()
        let raised = h.clock.now
        await h.send(.alertsChanged([lowInsulin]))
        #expect(await h.coordinator.snapshot.raisedAt.values.map { $0 } == [raised])
        h.clock.advance(60)
        await h.send(.alertsChanged([lowInsulin, PumpAlert(id: 3, kind: .alarm, title: "Occlusion")]))
        #expect(await h.coordinator.snapshot.raisedAt.values.sorted() == [raised, h.clock.now])
        await h.send(.alertsChanged([]))
        #expect(await h.coordinator.snapshot.raisedAt.isEmpty)
        h.clock.advance(60)
        await h.send(.alertsChanged([lowInsulin]))
        #expect(await h.coordinator.snapshot.raisedAt.values.map { $0 } == [h.clock.now])
        let next = await h.relaunch()
        #expect(await next.coordinator.snapshot.active.count == 1)
        #expect(await next.coordinator.snapshot.raisedAt.isEmpty)
    }
}
