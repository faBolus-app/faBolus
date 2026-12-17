import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The pump's sounds and snooze, through the app: offered on a pump with no screen, sent through the policy, and
/// shown as the pump reports them afterwards. A t:slim is offered none.
@MainActor
@Suite struct MobiPumpSoundsAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    func read(_ phone: Phone, _ model: AppModel) async {
        await phone.driving(model) { await model.refreshPumpSounds() }
        _ = await phone.until(model) {
            model.pumpSounds != nil && model.pumpCGMSound != nil && model.pumpSnooze != nil
        }
    }

    @Test func aMobiOffersThemAndReadsAllThree() async {
        let (phone, model) = await connected(.mobi()) { $0.sounds.alerts = 3 }
        #expect(model.offersPumpSounds && model.canEditPumpAlerts)
        await read(phone, model)
        #expect(model.pumpSounds?.alerts == 3)
        #expect(model.pumpCGMSound == .normal)
        #expect(model.pumpSnooze == PumpAlertSnooze(enabled: false, minutes: 10))
    }

    /// The snooze and a sound saved together; what shows after is the pump's own read.
    @Test func theSnoozeAndASoundAreSavedAndTheirReadShows() async {
        let (phone, model) = await connected(.mobi())
        await read(phone, model)
        guard var sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        sounds.reminders = PumpSoundOption.vibrate.rawValue
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.savePumpSounds(snoozeMinutes: 20, sounds: sounds, cgm: cgm) }
        #expect(result == PumpAlertsResult(succeeded: true, message: PumpSoundsCopy.saved))
        #expect(await phone.until(model) { model.pumpSounds?.reminders == 3 })
        #expect(await phone.until(model) { model.pumpSnooze == PumpAlertSnooze(enabled: true, minutes: 20) })
    }

    /// Nothing changed: nothing is sent.
    @Test func noChangeSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        await read(phone, model)
        guard let sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.savePumpSounds(snoozeMinutes: 0, sounds: sounds, cgm: cgm) }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetPumpSoundsRequest.self).isEmpty)
    }

    /// A choice Tandem's Mobi app wouldn't offer sends nothing at all, not even the part that could go.
    @Test func aChoiceOffTandemsListsSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        await read(phone, model)
        guard var sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        var results: [PumpAlertsResult] = []
        await phone.driving(model) {
            results.append(await model.savePumpSounds(snoozeMinutes: 15, sounds: sounds, cgm: cgm))
            results.append(await model.savePumpSounds(snoozeMinutes: 20, sounds: sounds, cgm: .soft))
            sounds.bolus = PumpSoundOption.mediumBeep.rawValue
            results.append(await model.savePumpSounds(snoozeMinutes: 20, sounds: sounds, cgm: cgm))
        }
        #expect(results.allSatisfy { !$0.succeeded })
        #expect(phone.mock.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetPumpSoundsRequest.self).isEmpty)
    }

    @Test func refusedSoundsAfterATakenSnoozeAreSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.soundsWriteStatus = 1 }
        await read(phone, model)
        guard let sounds = model.pumpSounds else { return }
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpSounds(snoozeMinutes: 30, sounds: sounds, cgm: .vibrate)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpSoundsCopy.snoozeOnly))
    }

    @Test func aRefusedSnoozeIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.snoozeWriteStatus = 1 }
        await read(phone, model)
        guard let sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.savePumpSounds(snoozeMinutes: 30, sounds: sounds, cgm: cgm) }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpSoundsCopy.notSaved))
        #expect(model.pumpSnooze == PumpAlertSnooze(enabled: false, minutes: 10))
    }

    @Test func readOnlyStopsThem() async {
        let (phone, model) = await connected(.mobi())
        await read(phone, model)
        model.settings.phoneReadOnly = true
        guard let sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.savePumpSounds(snoozeMinutes: 30, sounds: sounds, cgm: cgm) }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersPumpSounds)
        let sounds = PumpSounds(quickBolus: 0, bolus: 3, reminders: 0, alerts: 0, alarms: 0)
        await phone.driving(model) {
            await model.refreshPumpSounds()
            _ = await model.savePumpSounds(snoozeMinutes: 30, sounds: sounds, cgm: .normal)
        }
        #expect(phone.mock.pump.arrivals(of: PumpGlobalsRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetPumpSoundsRequest.self).isEmpty)
    }
}
