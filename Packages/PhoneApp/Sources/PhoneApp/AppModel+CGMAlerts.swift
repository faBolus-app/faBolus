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

    /// The pump's CGM alerts, only as read at or after `since`. A screen edits only what the pump reported after it
    /// opened or after its last save, never a reading kept from before (one from an earlier connection, or from
    /// before a save whose read-back hasn't come): each save's mask is worked out from it.
    public func pumpCGMGlucoseAlerts(readSince since: Date) -> PumpCGMGlucoseAlerts? {
        guard let read = pump.cgmGlucoseAlerts, read.receivedAt >= since else { return nil }
        return read.value
    }

    public func pumpCGMRateAlerts(readSince since: Date) -> PumpCGMRateAlerts? {
        guard let read = pump.cgmRateAlerts, read.receivedAt >= since else { return nil }
        return read.value
    }

    public func pumpCGMOutOfRangeAlert(readSince since: Date) -> PumpCGMOutOfRangeAlert? {
        guard let read = pump.cgmOutOfRangeAlert, read.receivedAt >= since else { return nil }
        return read.value
    }

    /// Reads the pump's CGM alerts again, when their screens open.
    public func refreshPumpCGMAlerts() async {
        guard offersPumpCGMAlerts else { return }
        await session.readPumpCGMAlerts()
    }

    private var mayEditPumpCGMAlerts: Bool {
        AccessPolicy.evaluate(.editPumpAlerts, surface: .phoneUI, context: access).allowed
    }

    /// Saves the high or low glucose alert. Nothing is sent unless the alerts were read at or after `readSince`,
    /// nor when nothing changed from that read.
    public func saveCGMGlucoseAlert(
        _ kind: PumpCGMGlucoseAlertKind, enabled: Bool, thresholdMgdl: Int, repeatMinutes: Int, readSince: Date
    ) async -> PumpAlertsResult {
        guard mayEditPumpCGMAlerts else { return Self.cgmAlertNotSent(PumpAlertsCopy.notSent) }
        guard let current = pumpCGMGlucoseAlerts(readSince: readSince) else {
            return Self.cgmAlertNotSent(PumpAlertsCopy.notSentNotRead)
        }
        guard
            let change = PumpCGMGlucoseAlertChange(
                kind: kind, enabled: enabled, thresholdMgdl: thresholdMgdl, repeatMinutes: repeatMinutes,
                current: current)
        else {
            let asked = PumpCGMGlucoseAlert(
                enabled: enabled, thresholdMgdl: thresholdMgdl, repeatMinutes: repeatMinutes)
            return Self.cgmAlertNotSent(unchanged: current.alert(kind) == asked)
        }
        return Self.cgmAlertResult(await session.saveCGMGlucoseAlert(change))
    }

    /// Saves the rise or fall alert, on a read of the alerts at or after `readSince`.
    public func saveCGMRateAlert(
        _ kind: PumpCGMRateAlertKind, enabled: Bool, mgdlPerMinute: Int, readSince: Date
    ) async -> PumpAlertsResult {
        guard mayEditPumpCGMAlerts else { return Self.cgmAlertNotSent(PumpAlertsCopy.notSent) }
        guard let current = pumpCGMRateAlerts(readSince: readSince) else {
            return Self.cgmAlertNotSent(PumpAlertsCopy.notSentNotRead)
        }
        guard
            let change = PumpCGMRateAlertChange(
                kind: kind, enabled: enabled, mgdlPerMinute: mgdlPerMinute, current: current)
        else {
            let asked = PumpCGMRateAlert(enabled: enabled, mgdlPerMinute: mgdlPerMinute)
            return Self.cgmAlertNotSent(unchanged: current.alert(kind) == asked)
        }
        return Self.cgmAlertResult(await session.saveCGMRateAlert(change))
    }

    /// Saves the out-of-range alert, on a read of it at or after `readSince`. Turning it off is sent only with
    /// `confirmedOff`, the user's yes to the question asked first: with it off, nothing tells them when the sensor's
    /// readings stop reaching the pump.
    public func saveCGMOutOfRangeAlert(enabled: Bool, minutes: Int, confirmedOff: Bool, readSince: Date) async
        -> PumpAlertsResult
    {
        guard mayEditPumpCGMAlerts else { return Self.cgmAlertNotSent(PumpAlertsCopy.notSent) }
        guard let current = pumpCGMOutOfRangeAlert(readSince: readSince) else {
            return Self.cgmAlertNotSent(PumpAlertsCopy.notSentNotRead)
        }
        guard let change = PumpCGMOutOfRangeChange(enabled: enabled, minutes: minutes, current: current) else {
            let asked = PumpCGMOutOfRangeAlert(enabled: enabled, minutes: minutes)
            return Self.cgmAlertNotSent(unchanged: current == asked)
        }
        guard !change.turnsOff || confirmedOff else {
            return Self.cgmAlertNotSent(PumpCGMAlertsCopy.notSentNotConfirmed)
        }
        return Self.cgmAlertResult(await session.saveCGMOutOfRangeAlert(change))
    }

    private static func cgmAlertResult(_ outcome: PumpWriteOutcome) -> PumpAlertsResult {
        switch outcome {
        case .accepted: return PumpAlertsResult(succeeded: true, message: PumpCGMAlertsCopy.saved)
        case .unconfirmed: return PumpAlertsResult(succeeded: false, message: PumpCGMAlertsCopy.unconfirmed)
        case .refused: return PumpAlertsResult(succeeded: false, message: PumpCGMAlertsCopy.notSaved)
        // faBolus held it back itself (a bolus, another save, no connection): never worded as the pump saying no.
        case .notSent: return cgmAlertNotSent(PumpAlertsCopy.notSentHeld)
        }
    }

    private static func cgmAlertNotSent(_ why: String) -> PumpAlertsResult {
        PumpAlertsResult(succeeded: false, message: why, sent: false)
    }

    /// Why no change was made: it matches the pump's read, or else a changed value is one faBolus doesn't offer.
    private static func cgmAlertNotSent(unchanged: Bool) -> PumpAlertsResult {
        cgmAlertNotSent(unchanged ? PumpAlertsCopy.notSentUnchanged : PumpAlertsCopy.notSentOutOfRange)
    }
}
