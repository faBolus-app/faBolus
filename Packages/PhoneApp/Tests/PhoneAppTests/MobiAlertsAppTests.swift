import Alerts
import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Alerts for a pump with no screen, through the app: its alarms repeat until acknowledged, dismissing one
/// acknowledges it and sends the pump its acknowledgement, and a malfunction comes up full screen. A t:slim
/// keeps one notification per alert and no full-screen message.
@MainActor
@Suite struct MobiAlertsAppTests {
    func connectedMobi(_ configure: (ScriptedPump) -> Void = { _ in }) async -> (Phone, AppModel) {
        let phone = Phone(profile: .mobi())
        phone.mock.pump.raisesNotices = true
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        return (phone, model)
    }

    func repeating(_ model: AppModel, _ identifier: String) async -> Bool {
        await model.alerts.snapshot.active.first { $0.identifier == identifier }?.repeatsUntilAcknowledged == true
    }

    static let alarm = PumpAlert(id: 3, kind: .alarm, title: "")

    @Test func aMobiRaisesTheCeilingAndItsAlarmRepeats() async {
        let (phone, model) = await connectedMobi()
        #expect(model.alertEscalationCeiling == .critical)
        #expect(await phone.until(model) { await model.alerts.escalationCeiling == .critical })
        phone.mock.pump.alarmBitmap = 1 << 3
        let id = AlertEngine.pumpAlertIdentifier(Self.alarm)
        #expect(await phone.until(model) { await repeating(model, id) })
    }

    /// Dismiss in the app: the repeat stops at once and the pump is sent its acknowledgement, after which the
    /// pump's read has the alarm gone.
    @Test func dismissingARepeatingAlarmAcknowledgesItAndClearsItOnThePump() async throws {
        let (phone, model) = await connectedMobi { $0.alarmBitmap = 1 << 3 }
        let id = AlertEngine.pumpAlertIdentifier(Self.alarm)
        #expect(await phone.until(model) { await repeating(model, id) })
        let alert = try #require(model.pump.alerts?.value.first { $0.kind == .alarm && $0.id == 3 })
        #expect(alert.remoteClear == .available)
        let task = Task { await model.dismiss(alert) }
        await phone.run(model, for: 5)
        #expect(await task.value == .cleared)
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).count == 1)
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.kind == .alarm } == false })
    }

    /// Acknowledge in the list of repeating alerts dismisses a pump alert on the pump too, as Tandem's one
    /// Dismiss does.
    @Test func acknowledgingAPumpAlertInTheAppDismissesItOnAMobi() async {
        let (phone, model) = await connectedMobi { $0.alarmBitmap = 1 << 3 }
        let id = AlertEngine.pumpAlertIdentifier(Self.alarm)
        #expect(await phone.until(model) { await repeating(model, id) })
        let task = Task { await model.acknowledgeFromApp(AlertEngine.repeatIdentifier(id)) }
        await phone.run(model, for: 5)
        #expect(await task.value == .cleared)
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).count == 1)
        #expect(!(await repeating(model, id)))
    }

    /// A real malfunction comes up full screen on a Mobi until closed; closing stops its repeat and sends the
    /// pump its acknowledgement, which counts once the pump no longer has it unacknowledged.
    @Test func aMobisMalfunctionComesUpFullScreenUntilClosed() async throws {
        let (phone, model) = await connectedMobi()
        phone.mock.pump.highestAam = (9, 0x1234)
        phone.mock.pump.malfunctionBitmap = 1 << 9
        #expect(await phone.until(model) { model.malfunctionScreen?.faultCode == "9-0x1234" })
        let malfunction = try #require(model.malfunctionScreen)
        #expect(await phone.until(model) { await repeating(model, AlertEngine.pumpAlertIdentifier(malfunction)) })
        #expect(model.malfunctionNeedsAcknowledging(malfunction))
        await phone.driving(model) { await model.closeMalfunctionScreen(malfunction) }
        #expect(model.malfunctionScreen == nil)
        #expect(!(await repeating(model, AlertEngine.pumpAlertIdentifier(malfunction))))
        #expect(model.pump.alerts?.value.contains { $0.isMalfunction } == true, "still listed")
        let sent = phone.mock.pump.arrivals(of: DismissNotificationRequest.self).map { Array($0.cargo.prefix(6)) }
        #expect(sent == [[9, 0, 0, 0, 4, 0]])
        #expect(model.malfunctionAcknowledgement(malfunction) == .cleared)
        #expect(!model.malfunctionNeedsAcknowledging(malfunction))

        // Gone from the pump, the result goes too: raised again on the same bit, it is acknowledged afresh.
        phone.mock.pump.malfunctionBitmap = 0
        #expect(await phone.until(model) { model.malfunctionAcknowledgement(malfunction) == nil })
        phone.mock.pump.malfunctionBitmap = 1 << 9
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.isMalfunction } == true })
        #expect(model.malfunctionNeedsAcknowledging(malfunction))
    }

    /// The pump refuses the acknowledgement: the message still closes, as Tandem's does, and the Alerts tab
    /// offers the acknowledgement again until the pump takes it.
    @Test func aRefusedMalfunctionAcknowledgementIsOfferedAgain() async throws {
        let (phone, model) = await connectedMobi { $0.malfunctionAcknowledgementStatus = 1 }
        phone.mock.pump.highestAam = (9, 0x1234)
        phone.mock.pump.malfunctionBitmap = 1 << 9
        #expect(await phone.until(model) { model.malfunctionScreen != nil })
        let malfunction = try #require(model.malfunctionScreen)
        await phone.driving(model) { await model.closeMalfunctionScreen(malfunction) }
        #expect(model.malfunctionScreen == nil)
        #expect(model.malfunctionAcknowledgement(malfunction) == .refused)
        #expect(model.malfunctionNeedsAcknowledging(malfunction))
        phone.mock.pump.malfunctionAcknowledgementStatus = 0
        await phone.driving(model) { await model.acknowledgeMalfunction(malfunction) }
        #expect(model.malfunctionAcknowledgement(malfunction) == .cleared)
        #expect(phone.mock.pump.unacknowledgedMalfunctions == 0)
    }

    /// A t:slim shows its malfunction on its own screen: none comes up on the phone, nothing repeats, and a
    /// dismiss acknowledges nothing it didn't before.
    @Test func aTslimsMalfunctionStaysInTheList() async throws {
        let phone = Phone()
        phone.mock.pump.alarmBitmap = 1 << 5
        phone.mock.pump.malfunctionBitmap = 1 << 5
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.alerts?.value.contains { $0.isMalfunction } == true }
        #expect(model.malfunctionScreen == nil)
        #expect(await model.alerts.snapshot.active.allSatisfy { !$0.repeatsUntilAcknowledged })
        #expect(await model.acknowledgeFromApp("pumpalert-2-5") == nil)
        let malfunction = try #require(model.pump.alerts?.value.first { $0.isMalfunction })
        #expect(!model.malfunctionNeedsAcknowledging(malfunction))
        #expect(await model.acknowledgeMalfunction(malfunction) == .unsupported)
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).isEmpty)
    }
}
