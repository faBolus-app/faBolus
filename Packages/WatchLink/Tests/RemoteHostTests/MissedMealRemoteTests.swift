@testable import Alerts
import Foundation
import RemoteProtocol
import Testing
import faBolusCore

@testable import RemoteHost

/// The missed-meal alert reaches the watch with Bolus and Dismiss, and the watch's answer addresses it on the
/// phone (owner: every prompt answerable from the watch). Nothing here doses.
@MainActor
@Suite struct MissedMealRemoteTests {
    static func missedMeal() -> ActiveAlert {
        ActiveAlert(
            AlertRequest(
                identifier: "advice.missedMeal", category: .missedMeal, severity: .info, level: .active,
                title: "Possible missed meal", body: "Your glucose is rising as if you ate without a bolus."))
    }

    @Test func onlyTheMissedMealAlertOffersBolusAndDismiss() {
        let pumpAlert = RemoteHostDismissTests.active("pump.alert.2", pump: RemoteHostDismissTests.pumpAlert)
        let items = StatusComposer.alertItems([Self.missedMeal(), pumpAlert])
        #expect(items.first { $0.id == "advice.missedMeal" }?.actions == [.bolus, .dismiss])
        #expect(items.first { $0.id == "pump.alert.2" }?.actions == [])
    }

    @Test func thePrefillGoesOnlyWithTheMissedMealAndOnlyWhenGiven() {
        #expect(StatusComposer.alertItems([Self.missedMeal()]).first?.prefillCarbs == nil)
        let carbs = StatusComposer.alertItems([Self.missedMeal()], missedMealPrefill: .carbs(grams: 34.6)).first
        #expect(carbs?.prefillCarbs == 35 && carbs?.prefillFoodMilliunits == nil)
        let units = StatusComposer.alertItems([Self.missedMeal()], missedMealPrefill: .foodUnits(2.3)).first
        #expect(units?.prefillFoodMilliunits == 2300 && units?.prefillCarbs == nil)
        let pumpAlert = RemoteHostDismissTests.active("pump.alert.2", pump: RemoteHostDismissTests.pumpAlert)
        #expect(StatusComposer.alertItems([pumpAlert], missedMealPrefill: .carbs(grams: 30)).first?.prefillCarbs == nil)
    }

    @Test func theWatchsAnswerAddressesIt() async {
        let rig = HostRig()
        await rig.start()
        await rig.host.alertsChanged([Self.missedMeal()])
        await rig.receive(fixture: "alertAction-dismiss")
        let actions = await rig.services.alertActions
        #expect(actions.map(\.id) == ["advice.missedMeal"])
        #expect(actions.map(\.action) == [.dismiss])
    }

    @Test func anActionOnAnAlertThatDoesntOfferItIsIgnored() async {
        let rig = HostRig()
        await rig.start()
        await rig.host.alertsChanged([
            RemoteHostDismissTests.active("pump.alert.2", pump: RemoteHostDismissTests.pumpAlert)
        ])
        await rig.receive(.alertAction(.init(requestId: "a1", alertId: "pump.alert.2", action: .dismiss)))
        await rig.receive(fixture: "alertAction-bolus")
        #expect(await rig.services.alertActions.isEmpty)
        #expect(await rig.services.dismissed.isEmpty)
    }
}
