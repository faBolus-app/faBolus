#if DEBUG
import Foundation
import PumpScript
import PumpSession
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The Debug menu through the app: its overrides saved and taken at launch, its writes behind the policy, a
/// factory reset forgetting the pump, and the dashboard's line while the API window is changed.
@MainActor
@Suite struct MobiDeveloperAppTests {
    func connected(
        _ profile: ScriptedPump.Profile = .mobi(), overrides: DebugOverrides = DebugOverrides(),
        configure: (ScriptedPump) -> Void = { _ in }
    ) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        overrides.save(to: phone.settings)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        // The developer writes go once the link has held.
        await phone.run(model, for: 25)
        return (phone, model)
    }

    static var withWrites: DebugOverrides {
        var overrides = DebugOverrides()
        overrides.developerWrites = true
        return overrides
    }

    @Test func theOverridesAreSavedAndReadBack() {
        let phone = Phone()
        var overrides = Self.withWrites
        overrides.mobiAPIWindow = MobiAPIWindowOverride(unrestricted: true)
        overrides.requestDelay = RequestDelay(request: "PumpStatusRequest", seconds: 5)
        overrides.fakeG7JoinTimeout = true
        overrides.save(to: phone.settings)
        #expect(DebugOverrides(defaults: phone.settings) == overrides)
        overrides.requestDelay = RequestDelay(request: "PumpStatusRequest", seconds: nil)
        overrides.save(to: phone.settings)
        let pastDeadline = DebugOverrides(defaults: phone.settings).requestDelay
        #expect(pastDeadline?.request == "PumpStatusRequest")
        #expect(pastDeadline?.seconds == nil, "the deadline and a second more")
        let empty = UserDefaults(suiteName: "nothing-saved-\(UUID().uuidString)")!
        #expect(DebugOverrides(defaults: empty) == DebugOverrides())
    }

    /// Off by default: no write is offered, and the dashboard says nothing.
    @Test func nothingIsOnByDefault() async {
        let (_, model) = await connected()
        #expect(!model.developerWritesOnThisLaunch)
        #expect(model.developerWritesUnavailableReason == DeveloperMenuCopy.writesOffReason)
        #expect(model.overriddenMobiAPIWindow == nil)
    }

    /// A factory reset with insulin stopped: the pump takes it and faBolus forgets it. Without the charging-pad
    /// warning nothing is sent, and the warning comes back.
    @Test func aFactoryResetForgetsThePump() async {
        let (phone, model) = await connected(overrides: Self.withWrites) { $0.suspended = true }
        #expect(model.developerWritesUnavailableReason == nil)
        var result = DeveloperWriteResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.factoryReset(typedSerial: "1693") }
        #expect(result == DeveloperWriteResult(succeeded: false, message: model.unpairWarning ?? "none"))
        #expect(phone.mock.pump.factoryResets.isEmpty && model.pairing != nil)
        await phone.driving(model) { result = await model.factoryReset(typedSerial: "1693", chargingPadWarned: true) }
        #expect(result == DeveloperWriteResult(succeeded: true, message: DeveloperMenuCopy.factoryResetDone))
        #expect(phone.mock.pump.factoryResets == [1693])
        #expect(model.pairing == nil)
    }

    /// A reset whose reply says nothing either way leaves the pump paired: the next connection shows whether it
    /// reset.
    @Test func anUnconfirmedResetKeepsThePump() async {
        let (phone, model) = await connected(overrides: Self.withWrites) {
            $0.suspended = true
            $0.developerWriteReply = []
        }
        var result = DeveloperWriteResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.factoryReset(typedSerial: "1693", chargingPadWarned: true) }
        #expect(!result.succeeded)
        #expect(result.message == DeveloperMenuCopy.sent(.unconfirmed, .factoryReset))
        #expect(model.pairing != nil)
    }

    @Test func insulinRunningIsSaid() async {
        let (phone, model) = await connected(overrides: Self.withWrites)
        var result = DeveloperWriteResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.factoryReset(typedSerial: "1693", chargingPadWarned: true) }
        #expect(result.message == DeveloperMenuCopy.refused(.insulinRunning, .factoryReset))
        #expect(model.pairing != nil)
    }

    /// The phone's read-only switch stops a developer write, as it stops every management write.
    @Test func readOnlyStopsThem() async {
        let (phone, model) = await connected(overrides: Self.withWrites)
        model.settings.phoneReadOnly = true
        var result = DeveloperWriteResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.activateShelfMode() }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: ActivateShelfModeRequest.self).isEmpty)
    }

    /// A t:slim is offered none, whatever the switch says.
    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2(), overrides: Self.withWrites) {
            $0.unsupportedReads = []
        }
        #expect(model.developerWritesUnavailableReason != nil)
        var result = DeveloperWriteResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.activateShelfMode() }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: ActivateShelfModeRequest.self).isEmpty)
    }

    /// While the window is changed the dashboard says which one is in force.
    @Test func theDashboardSaysTheWindow() async {
        var overrides = DebugOverrides()
        overrides.mobiAPIWindow = MobiAPIWindowOverride(minimum: PumpAPIVersion(major: 3, minor: 5))
        let (_, model) = await connected(overrides: overrides)
        #expect(model.overriddenMobiAPIWindow == "Mobi API 3.5 up to below 4.0 (Debug menu).")
    }

    /// The scripted pump's fake answers: a sensor-type change refused with the chosen acknowledgement.
    @Test func theFakeSensorTypeReply() async {
        let phone = Phone(profile: .mobi())
        var overrides = DebugOverrides()
        overrides.fakeSensorTypeAcknowledgement = 2
        phone.mock.applyFakeAnswers(overrides)
        guard case .reply(let reply)? = phone.mock.pump.answers[MessageKey(SetSensorTypeRequest.self)],
            let fake = reply as? SetSensorTypeResponse
        else {
            Issue.record("no fake reply")
            return
        }
        #expect(fake.status == 0 && fake.statusAcknowledgement == 2 && !fake.accepted)
        overrides.fakeSensorTypeAcknowledgement = nil
        phone.mock.applyFakeAnswers(overrides)
        #expect(phone.mock.pump.answers[MessageKey(SetSensorTypeRequest.self)] == nil)
    }
}
#endif
