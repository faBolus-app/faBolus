import Foundation
import faBolusCore

// MARK: - The pump's sounds and snooze

extension AppModel {
    /// The pump's sounds and snooze are set from the phone on the same pumps as its alerts. Never a t:slim, whose
    /// sounds are on its own screen.
    public var offersPumpSounds: Bool { offersPumpAlerts }

    /// The pump's sounds, its CGM alerts' sound and its snooze, as it last reported them.
    public var pumpSounds: PumpSounds? { pump.pumpSounds?.value }
    public var pumpCGMSound: PumpCGMSound? { pump.cgmAlertSound?.value }
    public var pumpSnooze: PumpAlertSnooze? { pump.alertSnooze?.value }

    /// Reads them again, when the screen opens.
    public func refreshPumpSounds() async {
        guard offersPumpSounds else { return }
        await session.readPumpSounds()
    }

    /// Saves the snooze and the sounds together, as Tandem's Mobi app's Save does: each only when it differs from
    /// what the pump last reported. Nothing is sent when neither does.
    public func savePumpSounds(snoozeMinutes: Int, sounds: PumpSounds, cgm: PumpCGMSound) async -> PumpAlertsResult {
        let snooze = PumpSnoozeChange(minutes: snoozeMinutes, current: pumpSnooze)
        let soundsChange = PumpSoundsChange(sounds: sounds, cgm: cgm, current: pumpSounds, currentCGM: pumpCGMSound)
        // A change that can't be sent (a choice off Tandem's lists, or sounds not read yet) sends nothing at all,
        // rather than half of what the user asked for.
        let snoozeAsked = snoozeMinutes != pumpSnooze?.shownMinutes
        let soundsAsked = sounds != pumpSounds || cgm != pumpCGMSound
        guard snooze != nil || soundsChange != nil, !snoozeAsked || snooze != nil, !soundsAsked || soundsChange != nil,
            AccessPolicy.evaluate(.editPumpAlerts, surface: .phoneUI, context: access).allowed
        else { return PumpAlertsResult(succeeded: false, message: PumpSoundsCopy.notSaved) }
        let save = await session.savePumpSounds(snooze: snooze, sounds: soundsChange)
        switch (save.snooze, save.sounds) {
        case (.accepted?, nil), (nil, .accepted?), (.accepted?, .accepted?):
            return PumpAlertsResult(succeeded: true, message: PumpSoundsCopy.saved)
        case (.unconfirmed?, _), (_, .unconfirmed?):
            return PumpAlertsResult(succeeded: false, message: PumpSoundsCopy.unconfirmed)
        case (.accepted?, _?): return PumpAlertsResult(succeeded: false, message: PumpSoundsCopy.snoozeOnly)
        default: return PumpAlertsResult(succeeded: false, message: PumpSoundsCopy.notSaved)
        }
    }
}
