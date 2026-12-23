import Alerts
import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The pump's sounds from a Focus and from a Shortcut, through the app and the simulated Mobi. A t:slim gets nothing.
@MainActor
@Suite struct MobiPumpSoundsAutomationAppTests {
    static let ask = PumpSoundsAsk(sounds: [.alerts: .lowBeep, .alarms: .vibrate], cgm: .soft)

    func connected(
        _ profile: ScriptedPump.Profile, follows: Bool = true, configure: (ScriptedPump) -> Void = { _ in }
    ) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        model.settings.pumpSoundsFollowFocus = follows
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    func focus(_ ask: PumpSoundsAsk, _ phone: Phone, _ model: AppModel) async {
        var focus = NightFocus.saved(phone.settings)
        focus.pumpSounds = ask
        focus.save(phone.settings)
        await phone.settle(model)
    }

    func run(_ ask: PumpSoundsAsk, _ phone: Phone, _ model: AppModel) async -> PumpSoundsShortcutResult {
        var result = PumpSoundsShortcutResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.runPumpSoundsShortcut(ask) }
        return result
    }

    /// The notices posted to show at once, not one the OS holds for later.
    func notices(_ phone: Phone) async -> [String] {
        await phone.notifications.added.filter { $0.category == .controlIQFocus && $0.fireDate == nil }.map(\.title)
    }

    func writes(_ phone: Phone) -> Int { phone.mock.pump.arrivals(of: SetPumpSoundsRequest.self).count }

    @Test func aFocusSetsThemAndPutsThemBack() async {
        let (phone, model) = await connected(.mobi()) { $0.sounds.reminders = 3 }
        await focus(Self.ask, phone, model)
        #expect(
            await phone.until(model) {
                model.pumpSoundsFocusPlanner.holdsChanges && !model.pumpSoundsFocusPlanner.isPending
            })
        let pump = phone.mock.pump
        #expect(pump.sounds.alerts == 2 && pump.sounds.alarms == 3 && pump.cgmSound == 1 && pump.sounds.reminders == 3)
        #expect(await phone.until(model) { model.logbook.contains { $0.title == "Pump sounds set for your Focus" } })
        await focus(PumpSoundsAsk(), phone, model)
        #expect(await phone.until(model) { !model.pumpSoundsFocusPlanner.holdsChanges })
        #expect(pump.sounds.alerts == 0 && pump.sounds.alarms == 0 && pump.cgmSound == 2 && pump.sounds.reminders == 3)
        #expect(writes(phone) == 2)
        // Held from the end of the Focus in case iOS suspends faBolus mid-write, and gone once they are back.
        #expect(await phone.until(model) { await withdrawn(phone) })
        #expect(await notices(phone).isEmpty)
        await model.shutdown()
    }

    /// The Focus ends while faBolus isn't running: the next launch puts the sounds back.
    @Test func aFocusThatEndedWhileClosedIsUndone() async {
        let (phone, first) = await connected(.mobi())
        await focus(Self.ask, phone, first)
        #expect(
            await phone.until(first) { phone.mock.pump.sounds.alerts == 2 && !first.pumpSoundsFocusPlanner.isPending })
        await first.shutdown()
        var ended = NightFocus.saved(phone.settings)
        ended.pumpSounds = PumpSoundsAsk()
        ended.save(phone.settings)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        #expect(await phone.until(model) { !model.pumpSoundsFocusPlanner.holdsChanges })
        #expect(phone.mock.pump.sounds.alerts == 0 && phone.mock.pump.cgmSound == 2)
        await model.shutdown()
    }

    /// Off, read-only or on a t:slim, a Focus sends nothing; read-only lets it go once it is off.
    @Test func aFocusNeedsTheSettingAndTheSwitch() async {
        let (phone, model) = await connected(.mobi(), follows: false)
        await focus(Self.ask, phone, model)
        await phone.run(model, for: 10)
        #expect(writes(phone) == 0)
        model.settings.phoneReadOnly = true
        model.settings.pumpSoundsFollowFocus = true
        await phone.run(model, for: 10)
        #expect(writes(phone) == 0 && model.pumpSoundsFocusPlanner.isPending)
        model.settings.phoneReadOnly = false
        #expect(await phone.until(model) { phone.mock.pump.sounds.alerts == 2 })
        await model.shutdown()
    }

    @Test func aRefusedFocusPostsANotice() async {
        let (phone, model) = await connected(.mobi()) { $0.soundsWriteStatus = 1 }
        await focus(Self.ask, phone, model)
        #expect(await phone.until(model) { await notices(phone) == ["Pump sounds not set"] })
        #expect(writes(phone) == 1)
        await model.shutdown()
    }

    /// Changing a sound on the screen while a Focus lasts keeps it past the Focus.
    @Test func aSaveOnTheScreenIsKept() async {
        let (phone, model) = await connected(.mobi())
        await focus(PumpSoundsAsk(sounds: [.alerts: .vibrate, .bolus: .vibrate]), phone, model)
        #expect(await phone.until(model) { model.pumpSounds?.alerts == 3 && !model.pumpSoundsFocusPlanner.isPending })
        guard var sounds = model.pumpSounds, let cgm = model.pumpCGMSound, let snooze = model.pumpSnooze else {
            Issue.record("not read")
            return
        }
        sounds.alerts = 1
        await phone.driving(model) {
            _ = await model.savePumpSounds(snoozeMinutes: snooze.shownMinutes, sounds: sounds, cgm: cgm)
        }
        await focus(PumpSoundsAsk(), phone, model)
        #expect(await phone.until(model) { !model.pumpSoundsFocusPlanner.holdsChanges })
        #expect(phone.mock.pump.sounds.alerts == 1 && phone.mock.pump.sounds.bolus == 0)
        await model.shutdown()
    }

    /// A Shortcut sets the kinds it names, once, and what it sets outlasts a Focus.
    @Test func aShortcutSetsThem() async {
        let (phone, model) = await connected(.mobi())
        await focus(PumpSoundsAsk(sounds: [.alerts: .vibrate]), phone, model)
        #expect(
            await phone.until(model) {
                model.pumpSoundsFocusPlanner.holdsChanges && !model.pumpSoundsFocusPlanner.isPending
            })
        #expect(await run(Self.ask, phone, model).succeeded)
        #expect(await run(Self.ask, phone, model).succeeded)
        #expect(writes(phone) == 2, "the second run found them so")
        await focus(PumpSoundsAsk(), phone, model)
        await phone.run(model, for: 10)
        let pump = phone.mock.pump
        #expect(pump.sounds.alerts == 2 && pump.sounds.alarms == 3 && pump.cgmSound == 1)
        #expect(await phone.until(model) { model.logbook.contains { $0.title == "Pump sounds set by a Shortcut" } })
        #expect(await notices(phone).isEmpty)
        await model.shutdown()
    }

    @Test func aShortcutThatCantSendSaysWhy() async {
        let (phone, model) = await connected(.mobi(), follows: false)
        #expect(await run(Self.ask, phone, model).message == PumpSoundsAutomationCopy.off)
        model.settings.pumpSoundsFollowFocus = true
        #expect(await run(PumpSoundsAsk(), phone, model).message == PumpSoundsAutomationCopy.nothingAsked)
        model.settings.phoneReadOnly = true
        #expect(await run(Self.ask, phone, model).message == PumpSoundsAutomationCopy.notAllowed)
        #expect(writes(phone) == 0)
        #expect(await phone.until(model) { await notices(phone).count == 2 })
        await model.shutdown()
    }

    // MARK: Putting back that is overdue

    /// The overdue notices handed to the notifications so far, the OS-held ones (`scheduled`) or the app's own.
    func overdue(_ phone: Phone, scheduled: Bool) async -> [AlertRequest] {
        await phone.notifications.added.filter {
            $0.identifier == AppModel.overduePumpSoundsIdentifier && ($0.fireDate != nil) == scheduled
        }
    }

    func withdrawn(_ phone: Phone, _ identifier: String = AppModel.overduePumpSoundsIdentifier) async -> Bool {
        await phone.notifications.removed.contains(identifier)
    }

    func logged(_ title: String, _ model: AppModel) -> Int { model.logbook.filter { $0.title == title }.count }

    /// A Focus's sounds on the pump, then the pump out of reach as the Focus ends.
    func leftWaiting(_ phone: Phone, _ model: AppModel) async {
        await focus(Self.ask, phone, model)
        #expect(
            await phone.until(model) { phone.mock.pump.sounds.alerts == 2 && !model.pumpSoundsFocusPlanner.isPending })
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        await focus(PumpSoundsAsk(), phone, model)
        #expect(model.pumpSoundsFocusPlanner.isPending)
        #expect(await phone.until(model) { await overdue(phone, scheduled: true).count == 1 })
    }

    /// The OS holds the notice; faBolus tells it itself a little ahead with no pump event to prompt it, in its
    /// place; and it goes once the sounds are back.
    @Test func soundsNotPutBackAreNoticedOnceThenWithdrawn() async {
        let (phone, model) = await connected(.mobi())
        await leftWaiting(phone, model)
        let held = await overdue(phone, scheduled: true).first
        #expect(held?.title == "The pump may still be quieter")
        #expect(
            held?.fireDate.map(PumpSoundsFocusPlanner.OverdueNotice.scheduled)
                == model.pumpSoundsFocusPlanner.overdueNotice)
        let before = ControlIQFocusPlanner.stopNoticeAfter - ControlIQFocusPlanner.overdueToldAhead - 30
        await phone.run(model, for: before, step: 10)
        #expect(await overdue(phone, scheduled: false).isEmpty)
        await phone.run(model, for: 40, step: 10)
        #expect(await phone.until(model) { await overdue(phone, scheduled: false).count == 1 })
        #expect(held?.fireDate.map { model.now < $0 } == true)
        let told = await overdue(phone, scheduled: false).first
        #expect(told?.title == "Pump sounds not put back yet")
        #expect(told?.body.contains("once the pump connects") == true)
        #expect(await phone.until(model) { logged("Pump sounds not put back yet", model) == 1 })
        #expect(await withdrawn(phone) == false)
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(model) { phone.mock.pump.sounds.alerts == 0 })
        #expect(await phone.until(model) { await withdrawn(phone) })
        #expect(await notices(phone) == ["Pump sounds not put back yet"])
        await model.shutdown()
    }

    /// Closed through the OS-held notice's time: the next launch logs it, alerts nobody again, and withdraws it once
    /// the sounds are back.
    @Test func soundsFoundOverdueAfterARelaunchArentAlertedAgain() async {
        let (phone, first) = await connected(.mobi())
        await leftWaiting(phone, first)
        await first.shutdown()
        phone.mock.clock.advance(by: ControlIQFocusPlanner.stopNoticeAfter + 60)
        let model = await phone.launch()
        #expect(await phone.until(model) { logged("Pump sounds not put back yet", model) == 1 })
        await phone.settle(model)
        #expect(await overdue(phone, scheduled: false).isEmpty)
        #expect(await overdue(phone, scheduled: true).count == 1)
        #expect(await withdrawn(phone) == false)
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(model) { phone.mock.pump.sounds.alerts == 0 })
        #expect(await phone.until(model) { await withdrawn(phone) })
        #expect(logged("Pump sounds not put back yet", model) == 1)
        await model.shutdown()
    }

    /// Launched again with the saved filter still asking and no answer from iOS: the user is told the pump may still
    /// be quieter.
    @Test func noAnswerFromIOSIsSaid() async {
        let (phone, first) = await connected(.mobi())
        await focus(Self.ask, phone, first)
        #expect(
            await phone.until(first) { phone.mock.pump.sounds.alerts == 2 && !first.pumpSoundsFocusPlanner.isPending })
        await first.shutdown()
        let model = await phone.launch()
        model.readFocusFilter = { false }
        await model.rereadFocusFilter()
        #expect(await phone.until(model) { await notices(phone).last == "Pump sounds: Focus unknown" })
        #expect(model.pumpSoundsFocusPlanner.holdsChanges)
        await model.shutdown()
    }

    /// Unpairing with a Focus's sounds on the pump says they were left there.
    @Test func unpairingDuringAFocusSaysTheSoundsWereLeft() async {
        let (phone, model) = await connected(.mobi())
        await focus(Self.ask, phone, model)
        #expect(
            await phone.until(model) { phone.mock.pump.sounds.alerts == 2 && !model.pumpSoundsFocusPlanner.isPending })
        #expect(await model.forgetPump(chargingPadWarned: true) == nil)
        #expect(await phone.until(model) { await notices(phone).last == "Pump sounds left as your Focus set them" })
        #expect(!model.pumpSoundsFocusPlanner.holdsChanges)
        await model.shutdown()
    }

    /// Pairing the same pump again keeps what a Focus changed on it, to be put back.
    @Test func pairingTheSamePumpAgainStillPutsThemBack() async throws {
        let (phone, model) = await connected(.mobi())
        await focus(Self.ask, phone, model)
        #expect(
            await phone.until(model) { phone.mock.pump.sounds.alerts == 2 && !model.pumpSoundsFocusPlanner.isPending })
        let pairing = try #require(model.pairing)
        let same = AppModel.FoundPump(
            peripheralID: pairing.peripheralID, name: pairing.advertisedName, model: pairing.model)
        // As the pairing sheet does: its scan closes the link first.
        await model.scanForPumps()
        _ = await phone.until(model) { model.pump.link != .connected }
        await phone.driving(model) {
            _ = try? await model.pair(same, code: ScriptedPump.mobiCode, chargingPadWarned: true)
        }
        #expect(await phone.until(model) { model.pump.link == .connected })
        #expect(model.pumpSoundsFocusPlanner.holdsChanges)
        #expect(await notices(phone).isEmpty)
        await focus(PumpSoundsAsk(), phone, model)
        #expect(await phone.until(model) { phone.mock.pump.sounds.alerts == 0 && phone.mock.pump.cgmSound == 2 })
        await model.shutdown()
    }

    /// Turning the setting off is an end too; the Focus's sounds wanted again, and the pump forgotten, are not.
    @Test func whatNoLongerWaitsIsWithdrawn() async {
        let (phone, model) = await connected(.mobi())
        await focus(Self.ask, phone, model)
        #expect(
            await phone.until(model) { phone.mock.pump.sounds.alerts == 2 && !model.pumpSoundsFocusPlanner.isPending })
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        model.settings.pumpSoundsFollowFocus = false
        #expect(await phone.until(model) { await overdue(phone, scheduled: true).count == 1 })
        model.settings.pumpSoundsFollowFocus = true
        #expect(await phone.until(model) { await withdrawn(phone) })
        await focus(PumpSoundsAsk(), phone, model)
        #expect(await phone.until(model) { await overdue(phone, scheduled: true).count == 2 })
        let earlier = await phone.notifications.removed.count
        #expect(await model.forgetPump(chargingPadWarned: true) == nil)
        #expect(
            await phone.until(model) {
                await phone.notifications.removed.dropFirst(earlier).contains(AppModel.overduePumpSoundsIdentifier)
            })
        await model.shutdown()
    }

    /// The pump back but refusing: that is said, and the overdue notice goes rather than stand beside it.
    @Test func soundsGivenUpWithdrawTheOverdueNotice() async {
        let (phone, model) = await connected(.mobi())
        await leftWaiting(phone, model)
        phone.mock.pump.soundsWriteStatus = 1
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(model) { await notices(phone).last == "Pump sounds not put back" })
        #expect(await phone.until(model) { await withdrawn(phone) })
        await phone.run(model, for: ControlIQFocusPlanner.stopNoticeAfter + 60, step: 10)
        #expect(await overdue(phone, scheduled: false).isEmpty)
        #expect(await notices(phone).last == "Pump sounds not put back")
        await model.shutdown()
    }

    /// A Control-IQ stop and the sounds waiting at once: both notices are held, both told, and neither takes the
    /// other's away; each goes when its own is done.
    @Test func aControlIQStopAndTheSoundsAreHeldTogether() async {
        let (phone, model) = await connected(.mobi()) {
            $0.controlIQEnabled = true
            $0.sleepSchedules[0].enabled = false
        }
        model.settings.controlIQFollowsFocus = true
        _ = await phone.until(model) { model.pump.controlIQ != nil && model.pump.cgmSessionActive != nil }
        let stop = AppModel.overdueStopIdentifier(.sleep)
        var both = NightFocus.saved(phone.settings)
        both.controlIQSleep = true
        both.pumpSounds = Self.ask
        both.save(phone.settings)
        #expect(
            await phone.until(model) { model.controlIQSwitchIsOn(.sleep) && phone.mock.pump.sounds.alerts == 2 })
        #expect(await phone.until(model) { !model.pumpSoundsFocusPlanner.isPending })
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        NightFocus().save(phone.settings)
        await phone.settle(model)
        #expect(await phone.until(model) { await overdue(phone, scheduled: true).count == 1 })
        #expect(model.focusHeldNotices?.map(\.identifier) == [stop, AppModel.overduePumpSoundsIdentifier])
        await phone.run(model, for: ControlIQFocusPlanner.stopNoticeAfter, step: 10)
        #expect(await phone.until(model) { await overdue(phone, scheduled: false).count == 1 })
        #expect(await notices(phone).contains("Control-IQ Sleep not stopped yet"))
        #expect(await withdrawn(phone) == false)
        #expect(await withdrawn(phone, stop) == false)
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(model) { phone.mock.pump.sounds.alerts == 0 && phone.mock.pump.modesSet == [1, 2] })
        #expect(await phone.until(model) { await withdrawn(phone) })
        #expect(await phone.until(model) { await withdrawn(phone, stop) })
        #expect(model.focusHeldNotices == [])
        await model.shutdown()
    }

    @Test func aTslimGetsNothing() async {
        let (phone, model) = await connected(.tslimX2())
        await focus(Self.ask, phone, model)
        #expect(await run(Self.ask, phone, model).message == PumpSoundsAutomationCopy.notOffered)
        await phone.run(model, for: 10)
        #expect(writes(phone) == 0 && phone.mock.pump.arrivals(of: PumpGlobalsRequest.self).isEmpty)
        await model.shutdown()
    }
}
