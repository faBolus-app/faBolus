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

    func notices(_ phone: Phone) async -> [String] {
        await phone.notifications.added.filter { $0.category == .controlIQFocus }.map(\.title)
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

    @Test func aTslimGetsNothing() async {
        let (phone, model) = await connected(.tslimX2())
        await focus(Self.ask, phone, model)
        #expect(await run(Self.ask, phone, model).message == PumpSoundsAutomationCopy.notOffered)
        await phone.run(model, for: 10)
        #expect(writes(phone) == 0 && phone.mock.pump.arrivals(of: PumpGlobalsRequest.self).isEmpty)
        await model.shutdown()
    }
}
