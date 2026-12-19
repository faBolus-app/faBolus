import Foundation
import faBolusCore

/// How a save of the pump's sounds and snooze went, in faBolus's words.
public struct PumpSoundsResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
    /// The snooze and sounds as the reads after the save found them; nil when nothing was sent. The app's mirrored
    /// pump state can lag this.
    public let after: PumpSoundsReport?

    public init(succeeded: Bool, message: String, after: PumpSoundsReport? = nil) {
        self.succeeded = succeeded
        self.message = message
        self.after = after
    }
}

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
    /// what the pump last reported. Nothing is sent when neither does. The words come from the pump's answers and
    /// the reads after them, never from the app's mirrored pump state, which can lag those reads.
    public func savePumpSounds(snoozeMinutes: Int, sounds: PumpSounds, cgm: PumpCGMSound) async -> PumpSoundsResult {
        let snooze = PumpSnoozeChange(minutes: snoozeMinutes, current: pumpSnooze)
        let soundsChange = PumpSoundsChange(sounds: sounds, cgm: cgm, current: pumpSounds, currentCGM: pumpCGMSound)
        // A change that can't be sent (a choice off Tandem's lists, or sounds not read yet) sends nothing at all,
        // rather than half of what the user asked for.
        let snoozeAsked = snoozeMinutes != pumpSnooze?.shownMinutes
        let soundsAsked = sounds != pumpSounds || cgm != pumpCGMSound
        guard offersPumpSounds, snooze != nil || soundsChange != nil, !snoozeAsked || snooze != nil,
            !soundsAsked || soundsChange != nil
        else { return PumpSoundsResult(succeeded: false, message: PumpSoundsCopy.notSentChoice) }
        guard AccessPolicy.evaluate(.editPumpAlerts, surface: .phoneUI, context: access).allowed else {
            return PumpSoundsResult(succeeded: false, message: PumpSoundsCopy.notSent)
        }
        return Self.pumpSoundsResult(await session.savePumpSounds(snooze: snooze, sounds: soundsChange))
    }

    /// The words for each way the save can end. Saved only with what it changed read back after it.
    static func pumpSoundsResult(_ save: PumpSoundsSave) -> PumpSoundsResult {
        guard let after = save.after else {
            // Nothing went: TandemKit wouldn't build it, or the session held it back (the pump out of reach, a
            // bolus it follows, another sounds save).
            let message = save.notBuilt ? PumpSoundsCopy.notSentChoice : PumpSoundsCopy.notSentBusy
            return PumpSoundsResult(succeeded: false, message: message)
        }
        switch (save.snooze, save.sounds) {
        case (.accepted?, nil), (nil, .accepted?), (.accepted?, .accepted?):
            return PumpSoundsResult(succeeded: true, message: PumpSoundsCopy.saved(after), after: after)
        case (.unconfirmed?, _), (_, .unconfirmed?):
            return PumpSoundsResult(succeeded: false, message: PumpSoundsCopy.unconfirmed, after: after)
        case (.accepted?, _?):
            return PumpSoundsResult(succeeded: false, message: PumpSoundsCopy.snoozeOnly, after: after)
        default:
            return PumpSoundsResult(succeeded: false, message: PumpSoundsCopy.notSaved, after: after)
        }
    }
}
