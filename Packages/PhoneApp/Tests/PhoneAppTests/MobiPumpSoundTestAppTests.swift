#if DEBUG
import Alerts
import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The Debug menu's sound test, through the app and the simulated Mobi: the pump beeps at the level asked for, and has
/// its own sounds again afterwards whatever went wrong.
@MainActor
@Suite struct MobiPumpSoundTestAppTests {
    private static let low = PumpSoundTestKind.all.choices[2].ask

    private func connected(
        _ profile: ScriptedPump.Profile = .mobi(), configure: (ScriptedPump) -> Void = { _ in }
    ) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    private func test(_ ask: PumpSoundsAsk, _ phone: Phone, _ model: AppModel) async -> String {
        var said = ""
        await phone.driving(model) { said = await model.testPumpSound(ask) }
        return said
    }

    private func isOwn(_ pump: ScriptedPump) -> Bool {
        pump.sounds.alarms == 0 && pump.sounds.alerts == 0 && pump.sounds.reminders == 3 && pump.cgmSound == 2
    }

    @Test func itBeepsAtTheLevelAndPutsThePumpsOwnBack() async throws {
        // Focus and Shortcuts off: the test needs neither.
        let (phone, model) = await connected { $0.sounds.reminders = 3 }
        #expect(!model.settings.pumpSoundsFollowFocus)
        let said = await test(Self.low, phone, model)
        #expect(said == "\(PumpSoundTestCopy.played) \(PumpSoundTestCopy.back)")
        let played = try #require(phone.mock.pump.soundsWhenPlayed.first)
        #expect(played.alarms == 2 && played.alerts == 2 && played.cgm == 1)
        #expect(phone.mock.pump.soundsPlayed == 1 && isOwn(phone.mock.pump))
        #expect(model.pumpSoundTestStep == .idle && model.pumpSoundsSource == .focus)
        #expect(await phone.notifications.added.filter { $0.category == .controlIQFocus && $0.fireDate == nil }.isEmpty)
        await model.shutdown()
    }

    @Test func oneKindLeavesTheOthers() async throws {
        let (phone, model) = await connected()
        _ = await test(PumpSoundTestKind.category(.alarms).choices[3].ask, phone, model)
        let played = try #require(phone.mock.pump.soundsWhenPlayed.first)
        #expect(played.alarms == 3 && played.alerts == 0 && played.cgm == 2)
        #expect(phone.mock.pump.sounds.alarms == 0)
        await model.shutdown()
    }

    /// Nothing is played at a sound the pump refused, and a beep refused still puts the sounds back.
    @Test func aRefusalSaysSoAndLeavesThePumpAsItWas() async {
        let (phone, model) = await connected {
            $0.sounds.reminders = 3
            $0.soundsWriteStatus = 1
        }
        #expect(await test(Self.low, phone, model) == "\(PumpSoundTestCopy.notSet) \(PumpSoundTestCopy.back)")
        #expect(phone.mock.pump.soundsPlayed == 0 && isOwn(phone.mock.pump))
        phone.mock.pump.soundsWriteStatus = nil
        phone.mock.pump.playSoundStatus = 1
        #expect(await test(Self.low, phone, model) == "\(PumpSoundTestCopy.notPlayed) \(PumpSoundTestCopy.back)")
        #expect(isOwn(phone.mock.pump))
        await model.shutdown()
    }

    /// faBolus is closed while the pump holds the test's sounds: the next launch puts its own back, though neither a
    /// Focus nor its switch is on.
    @Test func closingTheAppMidTestStillPutsThemBack() async {
        let (phone, first) = await connected { $0.sounds.reminders = 3 }
        let running = Task { await first.testPumpSound(Self.low) }
        #expect(await phone.until(first) { phone.mock.pump.soundsPlayed == 1 })
        #expect(phone.mock.pump.sounds.alarms == 2)
        // iOS holds a notice meanwhile, in case faBolus isn't opened again.
        let held = await phone.notifications.added.last { $0.identifier == AppModel.overduePumpSoundsIdentifier }
        #expect(held?.fireDate != nil && held?.body.contains("the sound test") == true)
        await first.shutdown()
        running.cancel()
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        #expect(await phone.until(model) { isOwn(phone.mock.pump) && !model.pumpSoundsFocusPlanner.holdsChanges })
        await model.shutdown()
        await phone.driving(first) { _ = await running.value }
    }

    /// During a Focus the test gives the pump back the Focus's sounds, and the Focus's end is told as the Focus's.
    @Test func aFocusTakesOverAgain() async {
        let (phone, model) = await connected()
        model.settings.pumpSoundsFollowFocus = true
        func focus(_ ask: PumpSoundsAsk) async {
            var focus = NightFocus.saved(phone.settings)
            focus.pumpSounds = ask
            focus.save(phone.settings)
            await phone.settle(model)
        }
        let pump = phone.mock.pump
        await focus(PumpSoundsAsk(sounds: [.alarms: .vibrate]))
        #expect(await phone.until(model) { pump.sounds.alarms == 3 && !model.pumpSoundsFocusPlanner.isPending })
        let said = await test(Self.low, phone, model)
        #expect(pump.soundsWhenPlayed.first?.alarms == 2)
        if said.hasSuffix(PumpSoundTestCopy.back) {
            #expect(pump.sounds.alarms == 3 && pump.sounds.alerts == 0)
        } else {
            #expect(said.hasSuffix(PumpSoundTestCopy.notBack))
            // iOS says again which Focus is on.
            await focus(PumpSoundsAsk(sounds: [.alarms: .vibrate]))
            #expect(await phone.until(model) { pump.sounds.alarms == 3 && !model.pumpSoundsFocusPlanner.isPending })
        }
        #expect(model.pumpSoundsSource == .focus)
        await focus(PumpSoundsAsk())
        #expect(await phone.until(model) { pump.sounds.alarms == 0 && !model.pumpSoundsFocusPlanner.holdsChanges })
        #expect(await phone.until(model) { model.logbook.contains { $0.title == "Pump sounds put back" } })
        await model.shutdown()
    }

    /// The phone turns read-only while the pump beeps, so its own sounds wait: it doesn't claim they are back, and puts
    /// them back once it may.
    @Test func itDoesntSayTheyAreBackWhileTheyWait() async {
        let (phone, model) = await connected { $0.sounds.reminders = 3 }
        let running = Task { await model.testPumpSound(Self.low) }
        #expect(await phone.until(model) { phone.mock.pump.soundsPlayed == 1 })
        model.settings.phoneReadOnly = true
        #expect(await phone.until(model) { !model.pumpSoundTestStep.isRunning })
        let said = await phone.value(of: running)
        #expect(said == "\(PumpSoundTestCopy.played) \(PumpSoundTestCopy.notBack)")
        #expect(phone.mock.pump.sounds.alarms == 2)
        model.settings.phoneReadOnly = false
        #expect(await phone.until(model) { isOwn(phone.mock.pump) && !model.pumpSoundsFocusPlanner.holdsChanges })
        await model.shutdown()
    }

    @Test func aTslimGetsNothing() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(await test(Self.low, phone, model) == PumpSoundTestCopy.unavailable)
        #expect(phone.mock.pump.arrivals(of: SetPumpSoundsRequest.self).isEmpty && phone.mock.pump.soundsPlayed == 0)
        await model.shutdown()
    }
}
#endif
