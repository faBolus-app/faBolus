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

    /// A save made from reports older than its screen's `readSince` sends nothing: the screen shows and edits only
    /// what the pump reported since it opened or last saved.
    @Test func aSaveFromAnOlderReadSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        await phone.driving(model) { await model.refreshPumpSounds() }
        guard let sounds = model.pumpSounds, let cgm = model.pumpCGMSound else {
            Issue.record("the sounds should be read")
            return
        }
        let opened = model.now.addingTimeInterval(1)
        var result = PumpSoundsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpSounds(snoozeMinutes: 20, sounds: sounds, cgm: cgm, readSince: opened)
        }
        #expect(result == PumpSoundsResult(succeeded: false, message: PumpSoundsCopy.notRead))
        #expect(phone.mock.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
    }

    @Test func aMobiOffersThemAndReadsAllThree() async {
        let (phone, model) = await connected(.mobi()) { $0.sounds.alerts = 3 }
        #expect(model.offersPumpSounds && model.canEditPumpAlerts)
        await read(phone, model)
        #expect(model.pumpSounds?.alerts == 3)
        #expect(model.pumpCGMSound == .normal)
        #expect(model.pumpSnooze == PumpAlertSnooze(enabled: false, minutes: 10))
    }

    /// The snooze and a sound saved together; the words and what shows after are the pump's own read.
    @Test func theSnoozeAndASoundAreSavedAndTheirReadShows() async {
        let (phone, model) = await connected(.mobi())
        await read(phone, model)
        guard var sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        sounds.reminders = PumpSoundOption.vibrate.rawValue
        var result = PumpSoundsResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.savePumpSounds(snoozeMinutes: 20, sounds: sounds, cgm: cgm) }
        let after = PumpSoundsReport(
            snooze: PumpAlertSnooze(enabled: true, minutes: 20),
            sounds: PumpSounds(quickBolus: 0, bolus: 0, reminders: 3, alerts: 0, alarms: 0), cgm: .normal)
        #expect(result == PumpSoundsResult(succeeded: true, message: PumpSoundsCopy.saved(after), after: after))
        #expect(await phone.until(model) { model.pumpSounds?.reminders == 3 })
        #expect(await phone.until(model) { model.pumpSnooze == PumpAlertSnooze(enabled: true, minutes: 20) })
    }

    /// Nothing changed: nothing is sent.
    @Test func noChangeSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        await read(phone, model)
        guard let sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        var result = PumpSoundsResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.savePumpSounds(snoozeMinutes: 0, sounds: sounds, cgm: cgm) }
        #expect(!result.succeeded && result.after == nil)
        #expect(phone.mock.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetPumpSoundsRequest.self).isEmpty)
    }

    /// A choice Tandem's Mobi app wouldn't offer sends nothing at all, not even the part that could go.
    @Test func aChoiceOffTandemsListsSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        await read(phone, model)
        guard var sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        var results: [PumpSoundsResult] = []
        await phone.driving(model) {
            results.append(await model.savePumpSounds(snoozeMinutes: 15, sounds: sounds, cgm: cgm))
            results.append(await model.savePumpSounds(snoozeMinutes: 20, sounds: sounds, cgm: .soft))
            sounds.bolus = PumpSoundOption.mediumBeep.rawValue
            results.append(await model.savePumpSounds(snoozeMinutes: 20, sounds: sounds, cgm: cgm))
        }
        #expect(results.allSatisfy { !$0.succeeded && $0.message == PumpSoundsCopy.notSentChoice })
        #expect(phone.mock.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetPumpSoundsRequest.self).isEmpty)
    }

    @Test func refusedSoundsAfterATakenSnoozeAreSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.soundsWriteStatus = 1 }
        await read(phone, model)
        guard let sounds = model.pumpSounds else { return }
        var result = PumpSoundsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpSounds(snoozeMinutes: 30, sounds: sounds, cgm: .vibrate)
        }
        #expect(!result.succeeded && result.message == PumpSoundsCopy.snoozeOnly)
        #expect(result.after?.cgm == .normal && result.after?.snooze == PumpAlertSnooze(enabled: true, minutes: 30))
    }

    @Test func aRefusedSnoozeIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.snoozeWriteStatus = 1 }
        await read(phone, model)
        guard let sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        var result = PumpSoundsResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.savePumpSounds(snoozeMinutes: 30, sounds: sounds, cgm: cgm) }
        #expect(!result.succeeded && result.message == PumpSoundsCopy.notSaved)
        #expect(result.after?.snooze == PumpAlertSnooze(enabled: false, minutes: 10))
        #expect(model.pumpSnooze == PumpAlertSnooze(enabled: false, minutes: 10))
    }

    @Test func readOnlyStopsThem() async {
        let (phone, model) = await connected(.mobi())
        await read(phone, model)
        model.settings.phoneReadOnly = true
        guard let sounds = model.pumpSounds, let cgm = model.pumpCGMSound else { return }
        var result = PumpSoundsResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.savePumpSounds(snoozeMinutes: 30, sounds: sounds, cgm: cgm) }
        #expect(result == PumpSoundsResult(succeeded: false, message: PumpSoundsCopy.notSent))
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

    /// Each way a save can end has its words; a status-0 save whose reads didn't come back whole is never saved, and
    /// a save the session held back says why nothing went.
    @Test func everyOutcomeHasItsWords() {
        let after = PumpSoundsReport(snooze: nil, sounds: nil, cgm: nil)
        func words(_ snooze: PumpWriteOutcome?, _ sounds: PumpWriteOutcome?, read: Bool = true, built: Bool = true)
            -> PumpSoundsResult
        {
            AppModel.pumpSoundsResult(
                PumpSoundsSave(snooze: snooze, sounds: sounds, after: read ? after : nil, notBuilt: !built))
        }
        #expect(words(.accepted, nil).succeeded && words(nil, .accepted).succeeded)
        #expect(words(.unconfirmed, nil).message == PumpSoundsCopy.unconfirmed)
        #expect(words(.accepted, .unconfirmed).message == PumpSoundsCopy.unconfirmed)
        #expect(words(.accepted, .refused).message == PumpSoundsCopy.snoozeOnly)
        #expect(words(.refused, .notSent).message == PumpSoundsCopy.notSaved)
        #expect(words(.notSent, nil, read: false).message == PumpSoundsCopy.notSentBusy)
        #expect(words(.notSent, nil, read: false, built: false).message == PumpSoundsCopy.notSentChoice)
    }
}
