import Alerts
import Foundation
import PumpScript
import Testing
import faBolusCore

@testable import PhoneApp

/// The paired pump's alert ceiling reaches the alert pipeline: a t:slim's is `.none`, so its alerts post one
/// notification each, exactly as before alarms could repeat.
@MainActor
@Suite struct AlarmCeilingTests {
    @Test func aTslimNeverRaisesTheCeiling() async {
        let phone = Phone()
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        #expect(model.pump.model == .tslimX2)
        #expect(model.alertEscalationCeiling == AlertEscalation.none)
        #expect(await model.alerts.escalationCeiling == AlertEscalation.none)
    }

    /// Acknowledging from the app reaches the pipeline, and an unknown identifier changes nothing.
    @Test func acknowledgingAnAlertThatIsntShowingDoesNothing() async {
        let phone = Phone()
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        let before = await model.alerts.snapshot
        await model.acknowledgeAlert("nothing-showing")
        #expect(await model.alerts.snapshot == before)
    }
}
