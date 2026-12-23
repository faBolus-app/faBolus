import Testing
import faBolusCore

@testable import Alerts

/// The notice that the phone can't send to the Garmin watch until faBolus is opened again.
@Suite struct WatchStuckTests {
    @Test func itIsToldOnceAndWithdrawnWhenSendsGoAgain() async {
        let h = await Harness.launch()
        await h.coordinator.watchStuckChanged(true)
        await h.coordinator.watchStuckChanged(true)
        let adds = await h.scheduler.adds
        #expect(adds.map(\.identifier) == [AlertEngine.watchStuckId])
        #expect(adds.first?.category == .watchStuck && adds.first?.level == .active)
        await h.coordinator.watchStuckChanged(false)
        #expect(await h.scheduler.held[AlertEngine.watchStuckId] == nil)
    }

    /// Opening the app again is what clears it, so the notice goes with the process that posted it.
    @Test func aRelaunchWithdrawsIt() async {
        let h = await Harness.launch()
        await h.coordinator.watchStuckChanged(true)
        let next = await h.relaunch()
        #expect(await next.scheduler.held[AlertEngine.watchStuckId] == nil)
    }

    @Test func itsSwitchTurnsItOff() async {
        let h = await Harness.launch()
        var policy = AlertPolicy()
        policy.setOn(false, for: .watchStuck)
        await h.coordinator.setPolicy(policy)
        await h.coordinator.watchStuckChanged(true)
        #expect(await h.scheduler.adds.isEmpty)
    }
}
