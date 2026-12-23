import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    private var offersPumpSounds: Bool {
        connectionCapabilities?.managementActions.contains(.pumpAlerts) == true && state.link.isConnected
    }

    /// Reads the pump's sounds, its snooze and its CGM alerts' sound, as Tandem's Mobi app does when its Pump Sounds
    /// screen opens.
    public func readPumpSounds() {
        guard offersPumpSounds else { return }
        let reads: [any TandemMessages.Message] = [
            PumpGlobalsRequest(), SnoozeSettingsRequest(), CGMHardwareInfoRequest()
        ]
        for read in reads where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) }) {
            enqueue([read], priority: .settings)
        }
    }

    /// Saves the snooze and the sounds as Tandem's Mobi app's Save does: the snooze (SetPumpAlertSnooze) first, when
    /// it changed, then, only once the pump takes it, the sounds (SetPumpSounds), when they changed. Tandem's app
    /// reads nothing back; faBolus reads all three again either way and returns that read, so the screen and its
    /// words show what the pump holds rather than what was asked.
    public func savePumpSounds(snooze: PumpSnoozeChange?, sounds: PumpSoundsChange?) async -> PumpSoundsSave {
        // Not while a bolus goes or a dose is being prepared, as the pump's other alert writes aren't: a save would
        // wait behind the bolus, and its reads would compete with the dose's. Nor beside another sounds save, whose
        // reads after it this one would race.
        guard offersPumpSounds, !bolusUnderway, preparingDose == 0, !pumpSoundsWriteUnderway else {
            return .notSent(snooze: snooze, sounds: sounds)
        }
        pumpSoundsWriteUnderway = true
        defer { pumpSoundsWriteUnderway = false }
        return await sendPumpSounds(snooze: snooze, sounds: sounds)
    }

    /// Sets the sounds with no tap (a Focus's or a Shortcut's), by the same write: reads them first, as every sound
    /// goes with each write, asks `choose` what they should be, and sends only what differs. `stillWanted` is asked
    /// with that read just before the write goes; false sends nothing.
    public func setPumpSounds(
        choose: @Sendable (PumpSoundsSetting) -> PumpSoundsSetting,
        stillWanted: @escaping @Sendable (PumpSoundsSetting) async -> Bool
    ) async -> PumpSoundsAutomationResult {
        guard offersPumpSounds, !bolusUnderway, preparingDose == 0, !pumpSoundsWriteUnderway else {
            return PumpSoundsAutomationResult(.notSent)
        }
        pumpSoundsWriteUnderway = true
        defer { pumpSoundsWriteUnderway = false }
        let first = await readPumpSoundsNow()
        guard let sounds = first.sounds, let cgm = first.cgm else { return PumpSoundsAutomationResult(.notRead) }
        let read = PumpSoundsSetting(sounds: sounds, cgm: cgm)
        let chosen = choose(read)
        guard chosen != read else { return PumpSoundsAutomationResult(.unchanged, read: read) }
        guard
            let change = PumpSoundsChange(sounds: chosen.sounds, cgm: chosen.cgm, current: sounds, currentCGM: cgm)
        else { return PumpSoundsAutomationResult(.refused, read: read) }
        // The reads took their turns: a bolus may have begun since.
        guard !bolusUnderway, preparingDose == 0 else { return PumpSoundsAutomationResult(.notSent, read: read) }
        let save = await sendPumpSounds(snooze: nil, sounds: change) { await stillWanted(read) }
        var after: PumpSoundsSetting?
        if let sounds = save.after?.sounds, let cgm = save.after?.cgm {
            after = PumpSoundsSetting(sounds: sounds, cgm: cgm)
        }
        let outcome: PumpSoundsAutomationOutcome
        switch save.sounds {
        case .accepted?:
            // Taken but kept otherwise (a level this pump doesn't have, say): not what was asked.
            outcome = after == chosen ? .done : .refused
        case .refused?: outcome = .refused
        case .unconfirmed?: outcome = .unconfirmed
        case .notSent?, nil: outcome = save.notBuilt ? .refused : .notSent
        }
        return PumpSoundsAutomationResult(outcome, read: read, after: after)
    }

    /// The writes and the reads after them, with `pumpSoundsWriteUnderway` held by the caller.
    private func sendPumpSounds(
        snooze: PumpSnoozeChange?, sounds: PumpSoundsChange?, stillWanted: (@Sendable () async -> Bool)? = nil
    ) async -> PumpSoundsSave {
        guard snooze != nil || sounds != nil else { return .notSent(snooze: nil, sounds: nil) }
        // Both are built before anything is sent, so a change TandemKit won't build sends neither.
        var snoozeRequest: SetPumpAlertSnoozeRequest?
        var soundsRequest: SetPumpSoundsRequest?
        if let snooze {
            snoozeRequest = built(Self.snoozeRequest(snooze), "SetPumpAlertSnooze")
            if snoozeRequest == nil { return .notSent(snooze: snooze, sounds: sounds, notBuilt: true) }
        }
        if let sounds {
            soundsRequest = built(Self.soundsRequest(sounds), "SetPumpSounds")
            if soundsRequest == nil { return .notSent(snooze: snooze, sounds: sounds, notBuilt: true) }
        }
        var snoozeOutcome: PumpWriteOutcome?
        if let request = snoozeRequest {
            // The reply has only its status; a short or empty one never counts as saved (TandemKit fails it closed).
            snoozeOutcome = await signedWrite(request) { ($0 as? SetPumpAlertSnoozeResponse)?.status }
        }
        // A first write held back (a bolus that began, the queue's wait) sent nothing: nothing more goes, nothing is
        // read after it, and the screen says it wasn't sent rather than that the pump didn't take it.
        if snoozeOutcome == .notSent { return .notSent(snooze: snooze, sounds: sounds) }
        var soundsOutcome: PumpWriteOutcome?
        if let request = soundsRequest {
            soundsOutcome = .notSent
            if snoozeOutcome == nil || snoozeOutcome == .accepted, !bolusUnderway, preparingDose == 0 {
                soundsOutcome = await signedWrite(
                    request,
                    status: { message in
                        guard let reply = message as? SetPumpSoundsResponse else { return nil }
                        // A short or empty reply never counts as saved, and `accepted` only on 0.
                        return reply.accepted ? 0 : max(reply.status, 1)
                    }, stillWanted: stillWanted)
            }
        }
        if snoozeOutcome == nil, soundsOutcome == .notSent { return .notSent(snooze: snooze, sounds: sounds) }
        let after = await readPumpSoundsNow()
        // A write the pump took counts only once what it changed is read back whole.
        if snoozeOutcome == .accepted, after.snooze == nil { snoozeOutcome = .unconfirmed }
        if soundsOutcome == .accepted, after.sounds == nil || after.cgm == nil { soundsOutcome = .unconfirmed }
        return PumpSoundsSave(snooze: snoozeOutcome, sounds: soundsOutcome, after: after)
    }

    /// The snooze write, or nil when TandemKit won't build it: minutes past a byte.
    static func snoozeRequest(_ change: PumpSnoozeChange) -> SetPumpAlertSnoozeRequest? {
        SetPumpAlertSnoozeRequest(snoozeEnabled: change.enabled, snoozeDurationMins: change.minutes)
    }

    /// The sounds write, or nil when TandemKit won't build it: a sound past its range. The button and fill-tubing
    /// sounds aren't offered: they go as `PumpSoundRules.unofferedSound` with their bits clear, so the pump keeps
    /// its own.
    static func soundsRequest(_ change: PumpSoundsChange) -> SetPumpSoundsRequest? {
        SetPumpSoundsRequest(
            button: PumpSoundRules.unofferedSound, quickBolus: change.sounds.quickBolus, bolus: change.sounds.bolus,
            reminder: change.sounds.reminders, alert: change.sounds.alerts, alarm: change.sounds.alarms,
            fillTubing: PumpSoundRules.unofferedSound, cgmProfile: change.cgm.rawValue,
            changes: SetPumpSoundsRequest.ChangeMask(rawValue: UInt8(truncatingIfNeeded: change.changes)))
    }

    /// The snooze, the sounds and the CGM sound from reads now, in the order Tandem's Mobi app reads them; each
    /// reply is published as any other read's is.
    private func readPumpSoundsNow() async -> PumpSoundsReport {
        let snooze = await soundsReply(SnoozeSettingsRequest(), as: SnoozeSettingsResponse.self)
        let globals = await soundsReply(PumpGlobalsRequest(), as: PumpGlobalsResponse.self)
        let hardware = await soundsReply(CGMHardwareInfoRequest(), as: CGMHardwareInfoResponse.self)
        return PumpSoundsReport(
            snooze: snooze.flatMap(PumpReadings.alertSnooze), sounds: globals.flatMap(PumpReadings.pumpSounds),
            cgm: hardware.flatMap(PumpReadings.cgmAlertSound))
    }

    private func soundsReply<R: TandemMessages.Message>(_ request: any TandemMessages.Message, as type: R.Type) async
        -> R?
    {
        guard case .reply(let reply) = await exchange(request, priority: .user) else { return nil }
        return reply.message as? R
    }
}
