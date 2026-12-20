import Foundation
import faBolusCore

// MARK: - The pump's CGM alerts

extension AppModel {
    /// The pump's CGM alerts are set from the phone on the same pumps as its other alerts. Never a t:slim, whose
    /// CGM alerts are on its own screen.
    public var offersPumpCGMAlerts: Bool { offersPumpAlerts }

    /// The pump's CGM alerts, as it last reported them.
    public var pumpCGMGlucoseAlerts: PumpCGMGlucoseAlerts? { pump.cgmGlucoseAlerts?.value }
    public var pumpCGMRateAlerts: PumpCGMRateAlerts? { pump.cgmRateAlerts?.value }
    public var pumpCGMOutOfRangeAlert: PumpCGMOutOfRangeAlert? { pump.cgmOutOfRangeAlert?.value }

    /// Reads the pump's CGM alerts again, when their screens open.
    public func refreshPumpCGMAlerts() async {
        guard offersPumpCGMAlerts else { return }
        await session.readPumpCGMAlerts()
    }

    private var mayEditPumpCGMAlerts: Bool {
        AccessPolicy.evaluate(.editPumpAlerts, surface: .phoneUI, context: access).allowed
    }

    /// Saves the high or low glucose alert. Nothing is sent when nothing changed from what the pump last reported.
    public func saveCGMGlucoseAlert(
        _ kind: PumpCGMGlucoseAlertKind, enabled: Bool, thresholdMgdl: Int, repeatMinutes: Int
    ) async -> PumpAlertsResult {
        guard
            let change = PumpCGMGlucoseAlertChange(
                kind: kind, enabled: enabled, thresholdMgdl: thresholdMgdl, repeatMinutes: repeatMinutes,
                current: pumpCGMGlucoseAlerts),
            mayEditPumpCGMAlerts
        else { return Self.cgmAlertResult(.notSent) }
        return Self.cgmAlertResult(await session.saveCGMGlucoseAlert(change))
    }

    /// Saves the rise or fall alert.
    public func saveCGMRateAlert(_ kind: PumpCGMRateAlertKind, enabled: Bool, mgdlPerMinute: Int) async
        -> PumpAlertsResult
    {
        guard
            let change = PumpCGMRateAlertChange(
                kind: kind, enabled: enabled, mgdlPerMinute: mgdlPerMinute, current: pumpCGMRateAlerts),
            mayEditPumpCGMAlerts
        else { return Self.cgmAlertResult(.notSent) }
        return Self.cgmAlertResult(await session.saveCGMRateAlert(change))
    }

    /// Saves the out-of-range alert. Turning it off is sent only with `confirmedOff`, the user's yes to the
    /// question asked first: with it off, nothing tells them when the sensor's readings stop reaching the pump.
    public func saveCGMOutOfRangeAlert(enabled: Bool, minutes: Int, confirmedOff: Bool) async -> PumpAlertsResult {
        guard
            let change = PumpCGMOutOfRangeChange(enabled: enabled, minutes: minutes, current: pumpCGMOutOfRangeAlert),
            mayEditPumpCGMAlerts
        else { return Self.cgmAlertResult(.notSent) }
        guard !change.turnsOff || confirmedOff else {
            return PumpAlertsResult(succeeded: false, message: PumpCGMAlertsCopy.notSentNotConfirmed)
        }
        return Self.cgmAlertResult(await session.saveCGMOutOfRangeAlert(change))
    }

    private static func cgmAlertResult(_ outcome: PumpWriteOutcome) -> PumpAlertsResult {
        switch outcome {
        case .accepted: return PumpAlertsResult(succeeded: true, message: PumpCGMAlertsCopy.saved)
        case .unconfirmed: return PumpAlertsResult(succeeded: false, message: PumpCGMAlertsCopy.unconfirmed)
        case .refused, .notSent: return PumpAlertsResult(succeeded: false, message: PumpCGMAlertsCopy.notSaved)
        }
    }
}
