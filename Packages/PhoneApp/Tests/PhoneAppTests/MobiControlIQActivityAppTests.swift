import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Exercise, Sleep and the sleep schedules from the phone, through the app: offered on a pump with no screen,
/// open as Tandem's Mobi app opens them, sent through the policy, and worded from the pump's next read. A t:slim
/// is offered none.
@MainActor
@Suite struct MobiControlIQActivityAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        phone.mock.pump.controlIQEnabled = true
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        _ = await phone.until(model) { model.pump.controlIQ != nil && model.pump.sleepSchedules != nil }
        return (phone, model)
    }

    @Test func aMobiOffersBoth() async {
        let (_, model) = await connected(.mobi())
        #expect(model.offersControlIQActivities && model.canSwitchControlIQActivity)
        #expect(model.offersSleepSchedules && model.canOpenSleepSchedules)
        #expect(model.sleepScheduleSlots?.count == 2)
        #expect(model.sleepSchedulesSummary == "Schedule 1 on")
    }

    /// Before Control-IQ and the schedules are read, the line says it doesn't know, never "Off".
    @Test func theSummaryIsUnknownUntilRead() async {
        let phone = Phone(profile: .mobi())
        let model = await phone.launch()
        #expect(model.pump.controlIQ == nil)
        #expect(model.sleepSchedulesSummary == PumpDisplay.unknown)
    }

    /// A refused save leaves the edit to retry; a taken one, even if the pump keeps it differently, shows the
    /// pump's report from then on.
    @Test func aSentSaveIsMarkedSent() async {
        let (phone, model) = await connected(.mobi()) { $0.sleepScheduleWriteStatus = 1 }
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x60, startMinutes: 13 * 60, endMinutes: 15 * 60)
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.saveSleepSchedule(slot: 1, edit) }
        #expect(!result.succeeded && !result.wasSent)
        phone.mock.pump.sleepScheduleWriteStatus = 0
        await phone.driving(model) { result = await model.saveSleepSchedule(slot: 1, edit) }
        #expect(result.succeeded && result.wasSent)
    }

    /// Starting Sleep while Exercise runs says what the pump's next read shows: Sleep on, Exercise off.
    @Test func sleepStartsAndTheWordsComeFromTheRead() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 2 }
        _ = await phone.until(model) { model.controlIQSwitchIsOn(.exercise) }
        var result = ControlIQActivityResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.sleep, on: true) }
        #expect(result == ControlIQActivityResult(succeeded: true, message: "Sleep started; Exercise is off now."))
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.sleep) && !model.controlIQSwitchIsOn(.exercise) })
        await phone.driving(model) { result = await model.setControlIQActivity(.sleep, on: false) }
        #expect(result == ControlIQActivityResult(succeeded: true, message: "Sleep stopped."))
    }

    @Test func aRefusalIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.setModesStatus = 1 }
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.exercise, on: true) }
        #expect(result == ControlIQActivityResult(succeeded: false, message: "Exercise didn't start."))
    }

    /// With Control-IQ off the switches and the schedules close, and say why; nothing is sent.
    @Test func controlIQOffClosesThem() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQEnabled = false }
        #expect(model.controlIQActivitiesClosed == .controlIQOff && !model.canSwitchControlIQActivity)
        #expect(model.sleepSchedulesClosed == .controlIQOff && !model.canOpenSleepSchedules)
        #expect(model.sleepSchedulesSummary == SleepScheduleCopy.controlIQOff)
        await phone.driving(model) { _ = await model.setControlIQActivity(.sleep, on: true) }
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
    }

    /// The switches need a CGM session running; the schedules don't, as in Tandem's app.
    @Test func noCGMSessionClosesOnlyTheSwitches() async {
        let (_, model) = await connected(.mobi()) { $0.cgmSessionState = 0 }
        #expect(model.controlIQActivitiesClosed == .noCGMSession)
        #expect(model.canOpenSleepSchedules)
    }

    @Test func aScheduleIsSavedAndShownAsThePumpReportsIt() async {
        let (phone, model) = await connected(.mobi())
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x60, startMinutes: 13 * 60, endMinutes: 15 * 60)
        #expect(model.sleepScheduleProblem(slot: 1, edit) == nil)
        var result = ControlIQActivityResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.saveSleepSchedule(slot: 1, edit) }
        #expect(result == ControlIQActivityResult(succeeded: true, message: "Schedule 2 saved."))
        #expect(await phone.until(model) { model.sleepScheduleSlots?[1] == edit })
        #expect(model.sleepSchedulesSummary == "Schedule 1 on\nSchedule 2 on")
    }

    /// The screen's refusals are the model's: the same start and end, and an overlap with the other slot.
    @Test func theScreensRefusalsSendNothing() async {
        let (phone, model) = await connected(.mobi())
        let same = ControlIQSleepSchedule(enabled: true, days: 0x7F, startMinutes: 60, endMinutes: 60)
        let overlapping = ControlIQSleepSchedule(enabled: true, days: 0x04, startMinutes: 6 * 60, endMinutes: 8 * 60)
        #expect(model.sleepScheduleProblem(slot: 1, same) == .sameTime)
        #expect(model.sleepScheduleProblem(slot: 1, overlapping) == .overlap)
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.saveSleepSchedule(slot: 1, overlapping) }
        #expect(result == ControlIQActivityResult(succeeded: false, message: "Schedule 2 wasn't saved."))
        #expect(phone.mock.pump.arrivals(of: SetSleepScheduleRequest.self).isEmpty)
    }

    @Test func readOnlyStopsBoth() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.sleep, on: true) }
        #expect(!result.succeeded)
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x60, startMinutes: 13 * 60, endMinutes: 15 * 60)
        await phone.driving(model) { result = await model.saveSleepSchedule(slot: 1, edit) }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetSleepScheduleRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersControlIQActivities && !model.canSwitchControlIQActivity)
        #expect(!model.offersSleepSchedules && !model.canOpenSleepSchedules)
        await phone.driving(model) { _ = await model.setControlIQActivity(.sleep, on: true) }
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x60, startMinutes: 13 * 60, endMinutes: 15 * 60)
        await phone.driving(model) { _ = await model.saveSleepSchedule(slot: 1, edit) }
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetSleepScheduleRequest.self).isEmpty)
    }
}
