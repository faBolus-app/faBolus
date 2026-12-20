import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    private var offersPumpCGMAlerts: Bool {
        connectionCapabilities?.managementActions.contains(.pumpAlerts) == true && state.link.isConnected
    }

    /// Only to a pump whose capabilities offer it; a t:slim gets nothing. Not while a bolus is being prepared or
    /// goes: none of these writes is on record from a real Mobi, so each waits while a bolus is followed, as the
    /// pump's other alert writes do, and a save would sit unanswered until it ends.
    private var managesPumpCGMAlerts: Bool { offersPumpCGMAlerts && !bolusUnderway && preparingDose == 0 }

    /// Reads the pump's three CGM alert settings. Tandem's Mobi app shows them from what it has already read; faBolus
    /// keeps no such store, so it reads all three when the screen opens.
    public func readPumpCGMAlerts() {
        guard offersPumpCGMAlerts else { return }
        readCGMAlert([CGMGlucoseAlertSettingsRequest(), CGMRateAlertSettingsRequest(), CGMOORAlertSettingsRequest()])
    }

    /// Saves the high or low glucose alert (CGMHighLowAlert), then reads the pair again whatever the answer, as
    /// Tandem's Mobi app does. One CGM alert save at a time; a second is not sent.
    public func saveCGMGlucoseAlert(_ change: PumpCGMGlucoseAlertChange) async -> PumpWriteOutcome {
        guard managesPumpCGMAlerts,
            let request = built(
                CgmHighLowAlertRequest(
                    alertType: change.kind.rawValue, threshold: change.thresholdMgdl,
                    repeatDurationMinutes: change.repeatMinutes, enableAlert: change.enabled, bitmask: change.changes),
                "CgmHighLowAlert")
        else { return .notSent }
        let outcome = await oneAtATime(.pumpCGMAlerts) {
            await signedWrite(request) { message in
                guard let reply = message as? CgmHighLowAlertResponse else { return nil }
                return Self.status(reply.status, cargo: reply.cargo)
            }
        }
        readCGMAlert([CGMGlucoseAlertSettingsRequest()])
        return outcome
    }

    /// Saves the rise or fall alert (CGMRiseFallAlert), then reads the pair again.
    public func saveCGMRateAlert(_ change: PumpCGMRateAlertChange) async -> PumpWriteOutcome {
        guard managesPumpCGMAlerts,
            let request = built(
                CgmRiseFallAlertRequest(
                    alertType: change.kind.rawValue, enable: change.enabled, mgPerDl: change.mgdlPerMinute,
                    bitmask: change.changes), "CgmRiseFallAlert")
        else { return .notSent }
        let outcome = await oneAtATime(.pumpCGMAlerts) {
            await signedWrite(request) { message in
                guard let reply = message as? CgmRiseFallAlertResponse else { return nil }
                return Self.status(reply.status, cargo: reply.cargo)
            }
        }
        readCGMAlert([CGMRateAlertSettingsRequest()])
        return outcome
    }

    /// Saves the out-of-range alert (CGMOutOfRangeAlert), then reads it again.
    public func saveCGMOutOfRangeAlert(_ change: PumpCGMOutOfRangeChange) async -> PumpWriteOutcome {
        guard managesPumpCGMAlerts,
            let request = built(
                CgmOutOfRangeAlertRequest(enable: change.enabled, alertDelay: change.minutes, bitmask: change.changes),
                "CgmOutOfRangeAlert")
        else { return .notSent }
        let outcome = await oneAtATime(.pumpCGMAlerts) {
            await signedWrite(request) { message in
                guard let reply = message as? CgmOutOfRangeAlertResponse else { return nil }
                return Self.status(reply.status, cargo: reply.cargo)
            }
        }
        readCGMAlert([CGMOORAlertSettingsRequest()])
        return outcome
    }

    private func readCGMAlert(_ reads: [any TandemMessages.Message]) {
        for read in reads where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) }) {
            enqueue([read], priority: .settings)
        }
    }
}
