import Foundation
import Testing
import faBolusCore

@testable import Alerts

/// A pump notification that leaves the pump's list (cleared on the pump, or from the phone or a remote
/// once the pump confirms it) leaves everything the phone shows: its notification is withdrawn, pending or
/// delivered, and it is gone from the snapshot the in-app list, the Live Activity, the widgets, the Hue
/// lights and the watch read. A t:slim's alerts post one notification each, with no repeat and no escalation
/// (its `maxAlertEscalation` is `.none`), so its identifier is all there is to withdraw.
@Suite struct PumpClearTests {
    static let lowInsulin = PumpAlert(id: 0, kind: .alert, title: "Low insulin", detail: "20 U left")
    static let occlusion = PumpAlert(id: 2, kind: .alarm, title: "Occlusion", isDismissable: false)

    @Test func aClearedPumpAlertLeavesEverySurface() async {
        let h = await Harness.launch()
        let snapshots = await h.coordinator.snapshots()
        await h.send(.alertsChanged([Self.lowInsulin, Self.occlusion]))
        let id = AlertEngine.pumpAlertIdentifier(Self.lowInsulin)
        #expect(await h.scheduler.held[id] != nil)
        #expect(await h.coordinator.snapshot.active.map(\.identifier).contains(id))
        #expect(await h.scheduler.held.values.allSatisfy { $0.escalation == .none })

        await h.send(.alertsChanged([Self.occlusion]))
        #expect(await h.scheduler.held[id] == nil)
        #expect(await h.scheduler.removed == [id])
        let snapshot = await h.coordinator.snapshot
        #expect(!snapshot.active.map(\.identifier).contains(id))
        #expect(snapshot.active.map(\.identifier) == [AlertEngine.pumpAlertIdentifier(Self.occlusion)])
        #expect(!snapshot.conditions.contains(.pumpAlert(Self.lowInsulin)))
        // Published to the readers (the app model, which hands it to the watch and the Live Activity).
        var latest: AlertSnapshot?
        for await s in snapshots {
            latest = s
            if !s.active.map(\.identifier).contains(id) { break }
        }
        #expect(latest?.active.map(\.identifier).contains(id) == false)

        // The last one going leaves nothing showing.
        await h.send(.alertsChanged([]))
        #expect(await h.scheduler.held.isEmpty)
        #expect(await h.coordinator.snapshot.active.isEmpty)
        #expect(await h.coordinator.snapshot.conditions.isEmpty)
    }

    /// A clear that failed brings the notification back saying so; the pump clearing it later withdraws
    /// that one too.
    @Test func aFailedClearIsWithdrawnWhenThePumpClearsIt() async {
        let h = await Harness.launch()
        await h.send(.alertsChanged([Self.lowInsulin]))
        await h.coordinator.pumpClearFailed(Self.lowInsulin)
        let id = AlertEngine.pumpAlertIdentifier(Self.lowInsulin)
        #expect(await h.scheduler.held[id]?.body == AlertEngine.clearFailedBody())
        await h.send(.alertsChanged([]))
        #expect(await h.scheduler.held[id] == nil)
        #expect(await h.coordinator.snapshot.active.isEmpty)
    }

    /// A clear that lands while the engine's state can't be read (a launch before the first unlock) is still
    /// withdrawn once it can: the latest list is the one replayed.
    @Test func aClearWhileTheStateIsLockedIsWithdrawnOnUnlock() async {
        let store = MemoryAlertStore()
        let first = await Harness.launch(store: store)
        await first.send(.alertsChanged([Self.lowInsulin]))
        let id = AlertEngine.pumpAlertIdentifier(Self.lowInsulin)
        #expect(await first.scheduler.held[id] != nil)
        store.locked = true
        let next = await first.relaunch()
        await next.send(.alertsChanged([]))
        store.locked = false
        await next.coordinator.tick()
        #expect(await next.scheduler.held[id] == nil)
    }
}
