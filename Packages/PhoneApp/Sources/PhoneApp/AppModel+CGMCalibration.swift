import Foundation
import faBolusCore

/// How a calibration went, in faBolus's words, and what follows it.
public struct CGMCalibrationResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
    /// The low notice or the correction offer after a calibration the pump took; nil otherwise.
    public let followUp: CalibrationFollowUp?

    public init(succeeded: Bool, message: String, followUp: CalibrationFollowUp? = nil) {
        self.succeeded = succeeded
        self.message = message
        self.followUp = followUp
    }
}

// MARK: - Calibrating the pump's CGM

extension AppModel {
    /// The pump's CGM may be calibrated from the phone: a pump whose sensor is managed from the phone, connected, a
    /// session running in a recent read (`pumpCGMSession`, where a pending start counts, as for Stop) and out of
    /// warm-up. Never a t:slim, whose sensor is calibrated on the pump.
    public var canCalibrateCGM: Bool {
        managesPumpCGM
            && CGMCalibration.isOffered(
                connected: pump.link == .connected, sessionRunning: pumpCGMSession,
                sessionActive: pump.cgmSessionActive?.valueIfFresh(
                    within: freshness.settingsStatusStaleAfter, now: now),
                session: pump.cgmSession, sensorStarted: pump.cgmSessionTimes?.value.sensorStarted,
                lastReading: pump.glucose?.measuredAt, now: now)
    }

    /// Sends a fingerstick as a calibration through the policy, then says how it went from the pump's answer and the
    /// read after it, never from the app's mirrored pump state, which can lag that read. On the dose path: a
    /// calibration shifts every later reading. A calibration the pump took may be followed by a low notice or a
    /// correction offer (`CGMCalibration`); the offer sends nothing.
    public func calibrateCGM(mgdl: Int) async -> CGMCalibrationResult {
        let unit = settings.glucoseUnit
        guard CGMCalibration.isValid(mgdl: mgdl) else {
            return CGMCalibrationResult(succeeded: false, message: CGMCalibrationCopy.invalid(unit: unit))
        }
        guard canCalibrateCGM, AccessPolicy.evaluate(.calibrateCGM, surface: .phoneUI, context: access).allowed
        else { return CGMCalibrationResult(succeeded: false, message: CGMCalibrationCopy.notSentBusy) }
        // Judged before it goes: the pump may clear its request for a start-up calibration as it takes this one.
        let startUp = startUpCalibrationAsked
        let write = await session.calibrateCGM(mgdl: mgdl)
        guard write.outcome == .accepted else { return Self.calibrationResult(mgdl, write, unit: unit) }
        let last = write.after?.lastCalibration.map { pumpDisplay(now: now).age($0) }
        return Self.calibrationResult(
            mgdl, write, unit: unit, lastCalibration: last,
            followUp: CGMCalibration.followUp(calibrationInputs(mgdl, startUpCalibration: startUp), now: now))
    }

    /// Whether the pump asks for a start-up calibration, by an alerts read recent enough to count as current; nil when
    /// that isn't known.
    var startUpCalibrationAsked: Bool? {
        CGMCalibration.startUpCalibration(
            in: display.alerts?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now))
    }

    /// The words for each way a calibration can end. `lastCalibration` is the read after's time, as the screens
    /// word a time ("just now").
    static func calibrationResult(
        _ mgdl: Int, _ write: CGMCalibrationWrite, unit: GlucoseUnit, lastCalibration: String? = nil,
        followUp: CalibrationFollowUp? = nil
    ) -> CGMCalibrationResult {
        switch write.outcome {
        case .accepted:
            return CGMCalibrationResult(
                succeeded: true, message: CGMCalibrationCopy.taken(mgdl, unit: unit, lastCalibration: lastCalibration),
                followUp: followUp)
        case .refused:
            return CGMCalibrationResult(succeeded: false, message: CGMCalibrationCopy.refused)
        case .unconfirmed:
            return CGMCalibrationResult(succeeded: false, message: CGMCalibrationCopy.unconfirmed)
        case .notSent:
            // The session's checks held it back: the pump out of reach, a session it doesn't offer it in, a bolus
            // it follows or a dose being prepared, another Dexcom write.
            return CGMCalibrationResult(succeeded: false, message: CGMCalibrationCopy.notSentBusy)
        }
    }

    /// What the follow-up is decided from, each value only while it is current: the pump's calculator settings for
    /// the target and correction factor, its active insulin, Control-IQ, whether a bolus runs or waits, whether
    /// insulin is delivered, and whether the pump asked for a start-up calibration before this one went. Anything not
    /// current is unknown, which offers no correction.
    func calibrationInputs(_ mgdl: Int, startUpCalibration: Bool?) -> CGMCalibration.FollowUpInputs {
        let shown = pumpDisplay(now: now)
        let calculator = display.bolusCalculatorIfFresh(thresholds: freshness, now: now)
        let bolusState = display.bolusState?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)
        let bolusRunning: Bool? =
            bolusBlock != nil || !cancellableBoluses.isEmpty
            ? true : bolusState.map { $0 != .noBolus }
        let basal = display.basalDeliveryState?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)
        return CGMCalibration.FollowUpInputs(
            bgMgdl: mgdl, targetMgdl: calculator?.targetMgdl, correctionFactor: calculator?.correctionFactor,
            insulinOnBoardUnits: display.insulinOnBoardIfFresh(thresholds: freshness, now: now),
            controlIQOn: shown.controlIQ?.isEnabled, bolusRunning: bolusRunning,
            deliveringInsulin: basal.map { !$0.isSuspended },
            startUpCalibration: startUpCalibration)
    }

    /// Yes to the correction offer: the bolus screen opens with the fingerstick as its glucose, taken once while the
    /// offer is open. It sends nothing: the dose is sized, checked and confirmed on that screen, through the same
    /// path as every bolus. False when the offer has closed.
    @discardableResult
    public func openBolusForCalibration(_ offer: CalibrationCorrectionOffer) -> Bool {
        guard offer.isOpen(now: now) else { return false }
        // The offer opened as the pump took the fingerstick.
        bolusPrefill = .glucose(
            mgdl: offer.bgMgdl, measuredAt: offer.expiresAt.addingTimeInterval(-CGMCalibration.offerLifetime))
        bolusPrefillUntil = offer.expiresAt
        openBolusRequested = true
        return true
    }
}
