import Alerts
import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Exercise and Sleep following a Focus, through the app: the Focus filter starts the activity through the Actions
/// switch's path, stops only what it started, waits while a check fails and never sends after the Focus ends, and
/// each step is a logbook entry, a failure a notice too. A t:slim gets nothing.
@MainActor
@Suite struct MobiControlIQFocusAppTests {
    /// Connected with following a Focus turned on in faBolus, unless `follows` says otherwise.
    func connected(
        _ profile: ScriptedPump.Profile, follows: Bool = true, configure: (ScriptedPump) -> Void = { _ in }
    ) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        phone.mock.pump.controlIQEnabled = true
        // No sleep schedule runs: faBolus sets the pump's clock to the phone's local time, so whether the scripted
        // 22:00-07:00 night covers the test clock would depend on the time zone the tests run in.
        phone.mock.pump.sleepSchedules[0].enabled = false
        configure(phone.mock.pump)
        let model = await phone.launch()
        model.settings.controlIQFollowsFocus = follows
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        _ = await phone.until(model) { model.pump.controlIQ != nil && model.pump.cgmSessionActive != nil }
        return (phone, model)
    }

    /// The Focus filter as iOS would apply it: saved, which tells the app the Focus is known too.
    func focus(sleep: Bool = false, exercise: Bool = false, _ phone: Phone, _ model: AppModel) async {
        var focus = NightFocus.saved(phone.settings)
        focus.controlIQSleep = sleep
        focus.controlIQExercise = exercise
        focus.save(phone.settings)
        await phone.settle(model)
    }

    /// The notices posted to show at once.
    func notices(_ phone: Phone) async -> [String] {
        await phone.notifications.added.filter { $0.category == .controlIQFocus && $0.fireDate == nil }.map(\.title)
    }

    /// The notices handed to the OS to show later, for a stop still waiting.
    func scheduled(_ phone: Phone) async -> [AlertRequest] {
        await phone.notifications.added.filter { $0.category == .controlIQFocus && $0.fireDate != nil }
    }

    /// The overdue notice for `activity`, scheduled or the app's own, has been withdrawn.
    func withdrawn(_ phone: Phone, _ activity: ControlIQSwitch = .sleep) async -> Bool {
        await phone.notifications.removed.contains(AppModel.overdueStopIdentifier(activity))
    }

    func logged(_ title: String, _ model: AppModel) -> Bool { model.logbook.contains { $0.title == title } }

    /// A Control-IQ report from before a long gap says nothing about now: a Sleep Focus that begins then isn't
    /// settled as "already on" from it, and Sleep starts once a recent read shows it off.
    @Test func anOldReportDoesntSettleAStart() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 1 }
        #expect(model.controlIQSwitchIsOn(.sleep))
        phone.mock.pump.answers[MessageKey(ControlIQInfoV2Request.self)] = .silent
        phone.mock.pump.controlIQUserMode = 0
        await phone.run(model, for: model.freshness.settingsStatusStaleAfter + 60, step: 10)
        await focus(sleep: true, phone, model)
        #expect(phone.mock.pump.modesSet.isEmpty)
        #expect(!logged("Control-IQ Sleep already on", model))
        phone.mock.pump.answers[MessageKey(ControlIQInfoV2Request.self)] = nil
        await phone.run(model, for: 11 * 60, step: 10)
        #expect(await phone.until(model) { phone.mock.pump.modesSet == [1] })
        await model.shutdown()
    }

    @Test func aSleepFocusStartsSleepAndStopsItWhenItEnds() async {
        let (phone, model) = await connected(.mobi())
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.sleep) })
        #expect(phone.mock.pump.modesSet == [1])
        #expect(model.controlIQFocusPlanner.startedByFocus(.sleep))
        #expect(model.controlIQFocusStatus(.sleep) == "Started for your Focus")
        #expect(await phone.until(model) { logged("Control-IQ Sleep on", model) })

        await focus(phone, model)
        #expect(await phone.until(model) { !model.controlIQSwitchIsOn(.sleep) })
        #expect(phone.mock.pump.modesSet == [1, 2])
        #expect(await phone.until(model) { logged("Control-IQ Sleep off", model) })
        // Both went as asked: no notice.
        #expect(await notices(phone).isEmpty)
        await model.shutdown()
    }

    @Test func anExerciseFocusStartsExercise() async {
        let (phone, model) = await connected(.mobi())
        await focus(exercise: true, phone, model)
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.exercise) })
        #expect(phone.mock.pump.modesSet == [3])
        await model.shutdown()
    }

    /// A Sleep started by hand before the Focus is left alone, then and when the Focus ends.
    @Test func sleepStartedByHandIsLeftAlone() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 1 }
        _ = await phone.until(model) { model.controlIQSwitchIsOn(.sleep) }
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { logged("Control-IQ Sleep already on", model) })
        #expect(await notices(phone).isEmpty)
        await focus(phone, model)
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.modesSet.isEmpty)
        #expect(model.controlIQSwitchIsOn(.sleep))
        await model.shutdown()
    }

    /// Exercise started by hand: a Sleep Focus doesn't end it, sends nothing and says why.
    @Test func exerciseStartedByHandIsntEndedForSleep() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 2 }
        _ = await phone.until(model) { model.controlIQSwitchIsOn(.exercise) }
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { await notices(phone).last == "Control-IQ Sleep not started" })
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(model.controlIQSwitchIsOn(.exercise))
        await model.shutdown()
    }

    /// The phone read-only holds the start back, said once; it goes as soon as the switch is off again.
    @Test func aStartWaitsForTheChecks() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        await phone.settle(model)
        await focus(sleep: true, phone, model)
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.modesSet.isEmpty)
        #expect(await phone.until(model) { logged("Control-IQ Sleep waiting", model) })
        #expect(await notices(phone).isEmpty)
        #expect(model.controlIQFocusStatus(.sleep) == "Waiting to start for your Focus")
        model.settings.phoneReadOnly = false
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.sleep) })
        #expect(phone.mock.pump.modesSet == [1])
        await model.shutdown()
    }

    /// A start still waiting when the Focus ends is never sent.
    @Test func nothingIsSentAfterTheFocusEnds() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQEnabled = false }
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { logged("Control-IQ Sleep waiting", model) })
        await focus(phone, model)
        #expect(await phone.until(model) { await notices(phone) == ["Control-IQ Sleep not started"] })
        phone.mock.pump.controlIQEnabled = true
        await phone.run(model, for: 60)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// faBolus's Sleep running, then the pump out of reach as the Focus ends: the stop waits, untold.
    func stopWaiting(_ phone: Phone, _ model: AppModel) async {
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.sleep) })
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        await focus(phone, model)
        #expect(await phone.until(model) { logged("Control-IQ Sleep waiting", model) })
        #expect(model.controlIQFocusPlanner.pending(.sleep) == false)
    }

    /// A stop left waiting has the OS hold a notice for when it falls overdue, in case iOS suspends faBolus first.
    @Test func aStopLeftWaitingHasANoticeScheduled() async {
        let (phone, model) = await connected(.mobi())
        await stopWaiting(phone, model)
        #expect(await phone.until(model) { await scheduled(phone).count == 1 })
        let held = await scheduled(phone).first
        #expect(held?.identifier == AppModel.overdueStopIdentifier(.sleep))
        #expect(held?.fireDate != nil && held?.fireDate == model.controlIQFocusPlanner.stopOverdueAt)
        #expect(held?.title == "Control-IQ Sleep may still be on")
        #expect(held?.body.contains("Open faBolus to check whether Sleep stopped.") == true)
        #expect(await notices(phone).isEmpty)
        await model.shutdown()
    }

    /// A stop still waiting for the pump 15 minutes after its Focus ended posts a notice, with no pump event to
    /// prompt it; the stop still goes once the pump is back. The app's notice replaces the scheduled one under its
    /// identifier, so the user never has both, and nothing withdraws the app's afterwards.
    @Test func aStopStillWaitingAfterAQuarterHourIsNoticed() async {
        let (phone, model) = await connected(.mobi())
        await stopWaiting(phone, model)
        #expect(await phone.until(model) { await scheduled(phone).count == 1 })
        await phone.run(model, for: ControlIQFocusPlanner.stopNoticeAfter - 60, step: 10)
        #expect(await notices(phone).isEmpty)
        await phone.run(model, for: 120, step: 10)
        #expect(await phone.until(model) { await notices(phone) == ["Control-IQ Sleep not stopped yet"] })
        let told = await phone.notifications.added.last { $0.category == .controlIQFocus && $0.fireDate == nil }
        #expect(told?.identifier == AppModel.overdueStopIdentifier(.sleep))
        #expect(await withdrawn(phone) == false)
        #expect(phone.mock.pump.modesSet == [1])
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(model) { phone.mock.pump.modesSet == [1, 2] })
        #expect(await phone.until(model) { logged("Control-IQ Sleep off", model) })
        await phone.settle(model)
        #expect(await notices(phone) == ["Control-IQ Sleep not stopped yet"])
        #expect(await scheduled(phone).count == 1)
        #expect(await withdrawn(phone) == false)
        await model.shutdown()
    }

    /// A stop that goes within the 15 minutes stays quiet, then and afterwards, and its scheduled notice goes.
    @Test func aStopThatGoesInTimeIsQuiet() async {
        let (phone, model) = await connected(.mobi())
        await stopWaiting(phone, model)
        #expect(await phone.until(model) { await scheduled(phone).count == 1 })
        await phone.run(model, for: 5 * 60, step: 10)
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(model) { phone.mock.pump.modesSet == [1, 2] })
        #expect(await phone.until(model) { await withdrawn(phone) })
        await phone.run(model, for: ControlIQFocusPlanner.stopNoticeAfter, step: 10)
        #expect(await notices(phone).isEmpty)
        #expect(await scheduled(phone).count == 1)
        await model.shutdown()
    }

    /// The Focus back on wants no stop: the scheduled notice goes, and nothing is told later.
    @Test func theFocusBackOnWithdrawsTheScheduledNotice() async {
        let (phone, model) = await connected(.mobi())
        await stopWaiting(phone, model)
        #expect(await phone.until(model) { await scheduled(phone).count == 1 })
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { await withdrawn(phone) })
        #expect(model.controlIQFocusPlanner.stopOverdueAt == nil)
        #expect(await notices(phone).isEmpty)
        await model.shutdown()
    }

    /// Forgetting the pump forgets its stop, and the scheduled notice with it.
    @Test func forgettingThePumpWithdrawsTheScheduledNotice() async {
        let (phone, model) = await connected(.mobi())
        await stopWaiting(phone, model)
        #expect(await phone.until(model) { await scheduled(phone).count == 1 })
        #expect(await model.forgetPump(chargingPadWarned: true) == nil)
        #expect(await phone.until(model) { await withdrawn(phone) })
        await model.shutdown()
    }

    /// Both switches on: nothing is sent, and the user is told why.
    @Test func aFocusAskingForBothSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        await focus(sleep: true, exercise: true, phone, model)
        #expect(await phone.until(model) { await notices(phone).last == "Control-IQ Focus not followed" })
        #expect(await phone.until(model) { model.logbook.contains { $0.title == "Control-IQ Focus not followed" } })
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(model.controlIQFocusAsksBoth)
        await model.shutdown()
    }

    @Test func aRefusalIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.setModesStatus = 1 }
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { await notices(phone).last == "Control-IQ Sleep not started" })
        // Refused once, not tried again.
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).count == 1)
        await model.shutdown()
    }

    /// Off by default: a Focus sends nothing and says nothing. Turned on during the Focus, only the next one acts.
    @Test func nothingRunsUntilTurnedOnInFaBolus() async {
        let (phone, model) = await connected(.mobi(), follows: false)
        await focus(sleep: true, phone, model)
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(await notices(phone).isEmpty)
        model.settings.controlIQFollowsFocus = true
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await focus(phone, model)
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.sleep) })
        #expect(phone.mock.pump.modesSet == [1])
        await model.shutdown()
    }

    /// A relaunch with the saved filter still asking for Sleep and no answer from iOS: nothing is sent, and the
    /// user is told the Sleep faBolus started may still be on.
    @Test func aRelaunchWithNoAnswerFromIOSSendsNothingAndSaysSo() async {
        let (phone, model) = await connected(.mobi())
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.sleep) })
        await model.shutdown()
        let again = await phone.launch()
        again.readFocusFilter = { false }
        await again.rereadFocusFilter()
        #expect(await phone.until(again) { await notices(phone).last == "Control-IQ Sleep: Focus unknown" })
        await phone.run(again, for: 10)
        #expect(phone.mock.pump.modesSet == [1])
        #expect(again.controlIQFocusPlanner.startedByFocus(.sleep))
        await again.shutdown()
    }

    /// Unpairing forgets what faBolus started for the Focus: nothing is stopped on whatever pump comes next.
    @Test func unpairingForgetsWhatWasStarted() async {
        let (phone, model) = await connected(.mobi())
        await focus(sleep: true, phone, model)
        #expect(await phone.until(model) { model.controlIQFocusPlanner.startedByFocus(.sleep) })
        #expect(await model.forgetPump(chargingPadWarned: true) == nil)
        #expect(!model.controlIQFocusPlanner.startedByFocus(.sleep))
        #expect(model.controlIQFocusPlanner.pending(.sleep) == nil)
        await model.shutdown()
    }

    @Test func aTslimGetsNothing() async {
        let (phone, model) = await connected(.tslimX2())
        await focus(sleep: true, phone, model)
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(await notices(phone).isEmpty)
        #expect(!model.alertSwitches.contains(.controlIQFocus))
        await model.shutdown()
    }
}
