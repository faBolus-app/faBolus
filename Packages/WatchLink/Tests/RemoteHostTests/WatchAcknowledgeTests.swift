@testable import Alerts
import Foundation
import RemoteProtocol
import Testing
@testable import faBolusCore

@testable import RemoteHost

/// The watch acknowledges what repeats until acknowledged, as the phone does: Acknowledge on an alert it can't
/// clear on the pump, and its Clear on one it can. A deliberate action on the watch reaches the pump as an
/// interaction; a poll that isn't one never does.
@MainActor
@Suite struct WatchAcknowledgeTests {
    static func repeating(_ id: String, pump: PumpAlert?, repeating: Bool = true) -> ActiveAlert {
        ActiveAlert(
            AlertRequest(
                identifier: id, category: pump == nil ? .bolusReconciliation : .pumpAlert, severity: .critical,
                level: .active, title: "Alarm", body: "", pumpAlert: pump), repeating: repeating)
    }

    static let malfunction = PumpAlert(
        id: 9, kind: .alarm, title: "Pump malfunction", isDismissable: false, malfunctionCode: 9)
    static let occlusion = PumpAlert(id: 3, kind: .alarm, title: "Occlusion", remoteClear: .available)

    @Test func anAlertRepeatingOffersAcknowledge() {
        let items = StatusComposer.alertItems([
            Self.repeating("pumpalert-malfunction-9", pump: Self.malfunction),
            Self.repeating("pumpalert-2-3", pump: Self.occlusion),
            Self.repeating("bolus.unknown", pump: nil),
            Self.repeating("pumpalert-2-4", pump: Self.malfunction, repeating: false)
        ])
        #expect(items.first { $0.id == "pumpalert-malfunction-9" }?.actions == [.acknowledge])
        #expect(items.first { $0.id == "bolus.unknown" }?.actions == [.acknowledge])
        // One the watch may clear on the pump offers both: the watch clears it, which acknowledges it too.
        #expect(items.first { $0.id == "pumpalert-2-3" }?.actions == [.acknowledge])
        #expect(items.first { $0.id == "pumpalert-2-3" }?.dismissable == true)
        #expect(items.first { $0.id == "pumpalert-2-4" }?.actions == [], "not repeating")
    }

    @Test func theWatchsAcknowledgeReachesTheAlerts() async {
        let rig = HostRig()
        await rig.start()
        await rig.host.alertsChanged([Self.repeating("pumpalert-malfunction-9", pump: Self.malfunction)])
        await rig.receive(fixture: "alertAction-acknowledge")
        let actions = await rig.services.alertActions
        #expect(actions.map(\.id) == ["pumpalert-malfunction-9"])
        #expect(actions.map(\.action) == [.acknowledge])
        #expect(await rig.services.dismissed.isEmpty, "nothing goes to the pump")
    }

    /// Acknowledge on an alert that doesn't repeat, and Bolus or Dismiss on one that only repeats, are ignored.
    @Test func anAcknowledgeOnAnAlertNotRepeatingIsIgnored() async {
        let rig = HostRig()
        await rig.start()
        await rig.host.alertsChanged([
            Self.repeating("pumpalert-malfunction-9", pump: Self.malfunction, repeating: false),
            Self.repeating("bolus.unknown", pump: nil)
        ])
        await rig.receive(fixture: "alertAction-acknowledge")
        await rig.receive(.alertAction(.init(requestId: "a2", alertId: "bolus.unknown", action: .dismiss)))
        #expect(await rig.services.alertActions.isEmpty)
    }

    /// The watch's Clear on an alert that repeats acknowledges it as well as asking the pump.
    @Test func theWatchsClearOfARepeatingAlertAcknowledgesIt() async {
        let rig = HostRig()
        await rig.start()
        await rig.host.alertsChanged([Self.repeating("pumpalert-2-3", pump: Self.occlusion)])
        await rig.receive(.dismiss(DismissPayload(requestId: "d1", alertId: "pumpalert-2-3")))
        await rig.wait { await rig.services.dismissed.count == 1 }
        #expect(await rig.services.alertActions.map(\.action) == [.acknowledge])
    }

    /// A pump acknowledged on Dismiss that still lists the alert after it: the pump didn't clear it. On a t:slim
    /// the same outcome still says to clear it on the pump.
    @Test func notClearedOnAPumpWithNoScreenIsRefused() async {
        for (model, expected) in [(PumpModel.mobi, DismissResultToken.refused), (.tslimX2, .unsupported)] {
            let rig = HostRig()
            var state = PumpState()
            state.model = model
            await rig.services.set(state: state)
            await rig.services.set(dismissOutcome: .notCleared)
            await rig.start()
            await rig.host.alertsChanged([RemoteHostDismissTests.active("pumpalert-1-2", pump: Self.occlusion)])
            await rig.receive(.dismiss(DismissPayload(requestId: "d-\(model)", alertId: "pumpalert-1-2")))
            await rig.wait { rig.transport.dismissResults.contains { $0.requestId == "d-\(model)" } }
            #expect(rig.transport.dismissResults.first { $0.requestId == "d-\(model)" }?.result == expected, "\(model)")
        }
    }

    @Test func aPollTheUserActedOnIsAnInteractionAndNoOtherIs() async {
        let rig = HostRig()
        await rig.start()
        await rig.receive(fixture: "poll")
        await rig.receive(fixture: "poll-empty")
        #expect(await rig.services.userInteractions == 0)
        await rig.receive(fixture: "poll-user-acted")
        await rig.wait { await rig.services.userInteractions == 1 }
    }

    /// A new alert goes to the link at once, with when the phone raised it, for the diagnostics export.
    @Test func aNewAlertsAgeReachesTheLink() async {
        let rig = HostRig()
        await rig.start()
        let id = "pumpalert-2-3"
        await rig.host.alertsChanged(
            [Self.repeating(id, pump: Self.occlusion)], raisedAt: [id: HostRig.now.addingTimeInterval(-2)])
        await rig.settle()
        let timing = rig.link.state.telemetry.alertTimings.last
        #expect(timing?.raisedAt == rig.link.now - 2)
        #expect(timing?.handedAt == rig.link.now)
        #expect(timing?.deliveredAt != nil)
        #expect(rig.transport.statuses.last?.alerts.map(\.id) == [id])
    }
}
