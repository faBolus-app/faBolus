import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Exercise, Sleep and the sleep schedules from the phone, through the app: offered on a pump with no screen, open
/// when their rules allow, sent through the policy, and worded from the pump's next read. A t:slim is offered none.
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
        #expect(
            await phone.until(model) { model.controlIQSwitchIsOn(.sleep) && !model.controlIQSwitchIsOn(.exercise) })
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

    /// The switches need a CGM session running; the schedules don't.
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

    /// After a link loss longer than Control-IQ's window, the switches close as not read but still show the last
    /// activity read, as old: a scheduled Sleep may still run, so off isn't claimed. Nothing is sent from the old
    /// read, and the schedules line doesn't know.
    @Test func aControlIQReadTooLongAgoShowsTheLastActivityAsOldAndClosesThem() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 1 }
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.sleep) })
        #expect(model.oldControlIQActivity == nil)
        phone.mock.clock.advance(by: model.freshness.settingsStatusStaleAfter + 60)
        #expect(model.controlIQActivitiesClosed == .notRead && !model.canSwitchControlIQActivity)
        #expect(model.oldControlIQActivity == .sleep)
        #expect(model.controlIQSwitchIsOn(.sleep) && !model.controlIQSwitchIsOn(.exercise))
        #expect(model.sleepSchedulesClosed == .notRead && !model.canOpenSleepSchedules)
        #expect(model.sleepSchedulesSummary == PumpDisplay.unknown)
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.sleep, on: false) }
        #expect(!result.succeeded && !result.wasSent)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
    }

    /// An old read with neither activity on shows both switches off, marked as old, and closed.
    @Test func anOldReadWithNeitherOnShowsBothOffAsOld() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.canSwitchControlIQActivity)
        phone.mock.clock.advance(by: model.freshness.settingsStatusStaleAfter + 60)
        #expect(model.oldControlIQActivity == .normal && !model.canSwitchControlIQActivity)
        #expect(!model.controlIQSwitchIsOn(.sleep) && !model.controlIQSwitchIsOn(.exercise))
    }

    /// An old read shows its activity on only where it would have while recent: Sleep reported with Control-IQ off
    /// showed both switches off while fresh, and still does once it ages, marked old.
    @Test func anOldReadClaimsNoMoreThanItShowedWhileRecent() async {
        let (phone, model) = await connected(.mobi()) {
            $0.controlIQEnabled = false
            $0.controlIQUserMode = 1
        }
        #expect(model.controlIQActivitiesClosed == .controlIQOff)
        #expect(!model.controlIQSwitchIsOn(.sleep) && !model.controlIQSwitchIsOn(.exercise))
        phone.mock.clock.advance(by: model.freshness.settingsStatusStaleAfter + 60)
        #expect(model.oldControlIQActivity == .sleep && !model.canSwitchControlIQActivity)
        #expect(!model.controlIQSwitchIsOn(.sleep) && !model.controlIQSwitchIsOn(.exercise))
    }

    /// While an extended bolus's later part runs, neither write is offered or sent, and the reason is said.
    @Test func aBolusHoldsBoth() async {
        let (phone, model) = await connected(.mobi())
        let flow = BolusFlow(model: model)
        flow.mode = .units
        flow.unitsTyped("2")
        await phone.driving(model) { await flow.confirm() }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        #expect(phone.mock.pump.activeExtended != nil)
        #expect(model.controlIQWriteHeld == ControlIQActivityCopy.bolusGoing)
        #expect(!model.canSwitchControlIQActivity && !model.canSaveSleepSchedule)
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.sleep, on: true) }
        #expect(result == ControlIQActivityResult(succeeded: false, message: ControlIQActivityCopy.bolusGoing))
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x60, startMinutes: 13 * 60, endMinutes: 15 * 60)
        await phone.driving(model) { result = await model.saveSleepSchedule(slot: 1, edit) }
        #expect(result == ControlIQActivityResult(succeeded: false, message: ControlIQActivityCopy.bolusGoing))
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetSleepScheduleRequest.self).isEmpty)
    }

    /// A switch the pump didn't answer is never worded as done: it says the change may not have happened, with
    /// what the read after it shows, and counts as sent.
    @Test func anUnansweredSwitchIsWordedFromTheRead() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.nextAnswers[MessageKey(SetModesRequest.self)] = [.actedWithoutReply]
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.exercise, on: true) }
        let change = ControlIQActivityChange(
            outcome: .unconfirmed, after: ControlIQStatus(isEnabled: true, activity: .exercise))
        #expect(
            result
                == ControlIQActivityResult(
                    succeeded: false,
                    message: ControlIQActivityCopy.result(.exercise, on: true, change: change, before: .normal),
                    wasSent: true))
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.exercise) && model.canSwitchControlIQActivity })
    }

    /// Under the switches: how a press went, a success only while the pump still reports it, and a reason they closed
    /// in its place.
    @Test func theNoteFollowsThePump() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.controlIQActivitiesNote(after: nil) == nil)
        var result = ControlIQActivityResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.exercise, on: true) }
        let press = ControlIQActivityPress(.exercise, on: true, result: result)
        #expect(model.controlIQActivitiesNote(after: press) == "Exercise started.")
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.exercise) })
        #expect(model.controlIQActivitiesNote(after: press) == "Exercise started.")
        phone.mock.pump.controlIQUserMode = 0
        await phone.run(model, for: 11 * 60, step: 10)
        #expect(!model.controlIQSwitchIsOn(.exercise))
        #expect(model.controlIQActivitiesNote(after: press) == nil)
        phone.mock.pump.cgmSessionState = 0
        await phone.run(model, for: 11 * 60, step: 10)
        #expect(model.controlIQActivitiesNote(after: press) == ControlIQActivityCopy.closed(.noCGMSession))
        await model.shutdown()
    }

    /// A change no read has confirmed stays said while the switches close, until a read settles it.
    @Test func anUnsettledChangeIsSaidBeforeAClosedReason() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.answers[MessageKey(ControlIQInfoV2Request.self)] = .silent
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.exercise, on: true) }
        #expect(!result.succeeded && result.wasSent)
        let press = ControlIQActivityPress(.exercise, on: true, result: result)
        phone.mock.pump.cgmSessionState = 0
        for _ in 0..<80 where model.controlIQActivitiesClosed == nil { await phone.run(model, for: 10, step: 10) }
        #expect(model.controlIQActivitiesClosed == .noCGMSession)
        #expect(!model.controlIQWriteSettled)
        #expect(model.controlIQActivitiesNote(after: press) == result.message)
        await model.shutdown()
    }

    /// Opening the schedules' screen reads them again: one changed elsewhere shows, and is what an edit is checked with.
    @Test func openingTheSchedulesReadsThemAgain() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.sleepScheduleSlots?[1].enabled == false)
        phone.mock.pump.sleepSchedules[1] = (true, 0x60, 13 * 60, 15 * 60)
        await phone.driving(model) { await model.refreshSleepSchedules() }
        #expect(await phone.until(model) { model.sleepScheduleSlots?[1].enabled == true })
        await model.shutdown()
    }

    /// A taken switch whose read straight after is lost holds the next write, saying why, until a read shows what
    /// the pump runs. The read queued again is lost too here, so the hold is seen, and a second switch meanwhile
    /// sends nothing.
    @Test func aSwitchWithItsReadBackLostHoldsUntilARead() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.nextAnswers[MessageKey(ControlIQInfoV2Request.self)] = [.silent, .silent]
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.exercise, on: true) }
        #expect(!result.succeeded && result.wasSent)
        #expect(model.controlIQWrite?.answered == true && !model.controlIQWriteSettled)
        #expect(model.controlIQWriteHeld == ControlIQActivityCopy.waitingForPump)
        #expect(!model.canSwitchControlIQActivity)
        await phone.driving(model) { result = await model.setControlIQActivity(.sleep, on: true) }
        #expect(!result.succeeded && !result.wasSent && result.message == ControlIQActivityCopy.waitingForPump)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).count == 1)
        // The next timed Control-IQ read shows what the pump runs and lifts the hold.
        await phone.run(model, for: 11 * 60, step: 10)
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.exercise) })
        #expect(model.controlIQWrite == nil && model.canSwitchControlIQActivity)
    }

    /// A schedule save whose read-back is lost is marked sent, holds Save until the schedules are read again,
    /// and then shows the pump's slot.
    @Test func aSaveWithItsReadBackLostHoldsUntilTheSchedulesAreReadAgain() async {
        let (phone, model) = await connected(.mobi())
        // The read queued again is lost too, so the hold is seen.
        phone.mock.pump.nextAnswers[MessageKey(ControlIQSleepScheduleRequest.self)] = [.silent, .silent]
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x60, startMinutes: 13 * 60, endMinutes: 15 * 60)
        var result = ControlIQActivityResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.saveSleepSchedule(slot: 1, edit) }
        #expect(!result.succeeded && result.wasSent)
        #expect(result.message == SleepScheduleCopy.result(slot: 1, asked: edit, save: .init(outcome: .accepted)))
        #expect(!model.canSaveSleepSchedule && model.controlIQWriteHeld == ControlIQActivityCopy.waitingForPump)
        // A second save meanwhile, which would be checked against a slot the pump may no longer have, isn't sent.
        let other = ControlIQSleepSchedule(enabled: true, days: 0x60, startMinutes: 14 * 60, endMinutes: 16 * 60)
        #expect(model.sleepScheduleProblem(slot: 0, other) == nil)
        await phone.driving(model) { result = await model.saveSleepSchedule(slot: 0, other) }
        #expect(!result.succeeded && !result.wasSent && result.message == ControlIQActivityCopy.waitingForPump)
        #expect(phone.mock.pump.arrivals(of: SetSleepScheduleRequest.self).count == 1)
        // The hourly settings read brings the schedules in and lifts the hold.
        await phone.run(model, for: 61 * 60, step: 30)
        #expect(await phone.until(model) { model.sleepScheduleSlots?[1] == edit })
        #expect(model.controlIQWrite == nil && model.canSaveSleepSchedule)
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
        let reads = phone.mock.pump.arrivals(of: ControlIQSleepScheduleRequest.self).count
        await phone.driving(model) { await model.refreshSleepSchedules() }
        #expect(phone.mock.pump.arrivals(of: ControlIQSleepScheduleRequest.self).count == reads)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetSleepScheduleRequest.self).isEmpty)
    }
}
