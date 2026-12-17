import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    private var offersPumpSounds: Bool {
        connectionCapabilities?.managementActions.contains(.pumpAlerts) == true && state.link.isConnected
    }

    /// Only to a pump whose capabilities offer it; a t:slim gets nothing. Not while a bolus goes, as the pump's other
    /// alert writes aren't: a save would wait behind the bolus being followed.
    private var managesPumpSounds: Bool { offersPumpSounds && !bolusUnderway }

    /// Reads the pump's sounds, its snooze and its CGM alerts' sound, as Tandem's Mobi app does when its Pump Sounds
    /// screen opens.
    public func readPumpSounds() {
        guard offersPumpSounds else { return }
        readAfterSoundsWrite([PumpGlobalsRequest(), SnoozeSettingsRequest(), CGMHardwareInfoRequest()])
    }

    /// Saves the snooze and the sounds as Tandem's Mobi app's Save does: the snooze (SetPumpAlertSnooze) first, when
    /// it changed, then, only once the pump takes it, the sounds (SetPumpSounds), when they changed. Tandem's app
    /// reads nothing back; faBolus reads all three again either way, so the screen shows what the pump holds.
    public func savePumpSounds(snooze: PumpSnoozeChange?, sounds: PumpSoundsChange?) async -> PumpSoundsSave {
        guard managesPumpSounds else {
            return PumpSoundsSave(snooze: snooze.map { _ in .notSent }, sounds: sounds.map { _ in .notSent })
        }
        var snoozeOutcome: PumpWriteOutcome?
        if let snooze {
            snoozeOutcome = .notSent
            // TandemKit reads an empty reply to it as refused.
            if let request = SetPumpAlertSnoozeRequest(
                snoozeEnabled: snooze.enabled, snoozeDurationMins: snooze.minutes)
            {
                snoozeOutcome = await signedWrite(request) { ($0 as? SetPumpAlertSnoozeResponse)?.status }
            }
        }
        var soundsOutcome: PumpWriteOutcome?
        if let sounds, snoozeOutcome == nil || snoozeOutcome == .accepted {
            soundsOutcome = .notSent
            // The button and fill-tubing sounds aren't offered: they go as Tandem's Mobi app sends them, its unknown
            // option with their bits clear, so the pump keeps its own.
            if let request = SetPumpSoundsRequest(
                button: SetPumpSoundsRequest.unchangedOption, quickBolus: sounds.sounds.quickBolus,
                bolus: sounds.sounds.bolus, reminder: sounds.sounds.reminders, alert: sounds.sounds.alerts,
                alarm: sounds.sounds.alarms, fillTubing: SetPumpSoundsRequest.unchangedOption,
                cgmProfile: sounds.cgm.rawValue,
                changes: SetPumpSoundsRequest.ChangeMask(rawValue: UInt8(truncatingIfNeeded: sounds.changes)))
            {
                soundsOutcome = await signedWrite(request) { ($0 as? SetPumpSoundsResponse)?.status }
            }
        }
        readAfterSoundsWrite([SnoozeSettingsRequest(), PumpGlobalsRequest(), CGMHardwareInfoRequest()])
        return PumpSoundsSave(snooze: snoozeOutcome, sounds: soundsOutcome)
    }

    private func readAfterSoundsWrite(_ reads: [any TandemMessages.Message]) {
        for read in reads where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) }) {
            enqueue([read], priority: .settings)
        }
    }
}
