import Foundation

/// A fingerstick sent to the pump's Dexcom as a calibration (RemoteBgEntry with its calibrate flag on), and what may
/// follow it. On the dose path: a calibration shifts every later reading the sensor gives, which Control-IQ and the
/// bolus calculator dose from.
public enum CGMCalibration {
    /// The fingersticks faBolus sends: the range a typed BG takes (`CalculatorGlucose`). No limits for this entry alone
    /// are on record; the sensor's own range still applies, and the pump says no past it.
    public static func isValid(mgdl: Int) -> Bool { CalculatorGlucose.isValid(mgdl: mgdl) }

    /// Calibrate is offered with the pump connected, a session running, and the sensor out of warm-up. Running is the
    /// pump's `cgmSessionRunning`, as every Dexcom offer takes it: active, or a start pending. A state faBolus doesn't
    /// know, or hasn't read, offers nothing.
    ///
    /// - Parameters:
    ///   - sessionRunning: whether the pump reports a session running (`PumpState.cgmSessionRunning`); nil when
    ///     not known.
    ///   - sessionActive: whether that session has started (`PumpState.cgmSessionActive`), rather than its start being
    ///     pending; nil when not known.
    ///   - session: the CGM session as last read, and when it was read, for its warm-up.
    ///   - sensorStarted: when the pump says the sensor started, if it said.
    ///   - lastReading: when the pump's latest CGM reading was measured, if it has one.
    public static func isOffered(
        connected: Bool, sessionRunning: Bool?, sessionActive: Bool?, session: Observed<PumpCGMSession>?,
        sensorStarted: Date?, lastReading: Date?, now: Date
    ) -> Bool {
        guard connected, sessionRunning == true else { return false }
        return outOfWarmUp(
            sessionActive: sessionActive, session: session, sensorStarted: sensorStarted, lastReading: lastReading,
            now: now)
    }

    /// The sensor is out of warm-up. CGM status C says how long its warm-up has left, counted from when it was
    /// read. Status B doesn't say, so there the sensor counts as warmed up once the pump has a CGM reading measured
    /// since it started: a Dexcom gives none while it warms up. Not with a start pending: whether the pump moves the
    /// start time then isn't known, and the last reading may be the old sensor's. Anything else counts as still warming
    /// up, which offers no calibration.
    public static func outOfWarmUp(
        sessionActive: Bool?, session: Observed<PumpCGMSession>?, sensorStarted: Date?, lastReading: Date?, now: Date
    ) -> Bool {
        if let session, let left = session.value.warmUpSecondsRemaining {
            return left <= 0 || now >= session.agedFrom.addingTimeInterval(TimeInterval(left))
        }
        guard sessionActive == true, let sensorStarted, let lastReading else { return false }
        return lastReading > sensorStarted
    }

    /// Under this a fingerstick is low: a low notice is shown after the calibration rather than a correction
    /// offered.
    public static let lowMgdl = 70

    /// How long the correction offer stays open: it closes by itself after 3 minutes.
    public static let offerLifetime: TimeInterval = 3 * 60

    /// The pump's CGM alerts that ask for the first and second start-up calibrations (pumpX2's FIRST_START_CALIBRATION
    /// and SECOND_START_CALIBRATION). While either shows, the calibration is one the sensor asked for to start, and
    /// nothing is offered after it.
    public static let startUpCalibrationAlertIds: Set<Int> = [16, 17]

    /// Whether `alerts` show a start-up calibration request; nil when the pump's alerts haven't been read.
    public static func startUpCalibration(in alerts: [PumpAlert]?) -> Bool? {
        alerts.map { $0.contains { $0.kind == .cgmAlert && startUpCalibrationAlertIds.contains($0.id) } }
    }

    /// What follows a calibration the pump took. Below 70 mg/dL: a low notice, unless it was the start-up
    /// calibration. At 70 or more: a correction offered only when every one of these holds: the target,
    /// correction factor and active insulin are known; the BG is above the target; Control-IQ is off; no
    /// bolus is running or waiting; insulin is being delivered; it wasn't the start-up calibration; and (BG −
    /// target) / correction factor − active insulin is above zero. Anything not known offers nothing. The
    /// offer sends nothing: its Yes only opens the bolus screen with the BG filled in.
    public static func followUp(_ inputs: FollowUpInputs, now: Date) -> CalibrationFollowUp? {
        if inputs.bgMgdl < lowMgdl {
            return inputs.startUpCalibration == true ? nil : .lowNotice
        }
        guard let target = inputs.targetMgdl, target > 0, let factor = inputs.correctionFactor, factor > 0,
            let iob = inputs.insulinOnBoardUnits, iob.isFinite, inputs.bgMgdl > target,
            inputs.controlIQOn == false, inputs.bolusRunning == false, inputs.deliveringInsulin == true,
            inputs.startUpCalibration == false
        else { return nil }
        let correction = Double(inputs.bgMgdl - target) / Double(factor) - iob
        guard correction > 0 else { return nil }
        return .correctionOffer(
            CalibrationCorrectionOffer(
                bgMgdl: inputs.bgMgdl, insulinOnBoardUnits: iob, expiresAt: now.addingTimeInterval(offerLifetime)))
    }

    /// What `followUp` decides from, each nil while not known.
    public struct FollowUpInputs: Sendable, Hashable {
        public var bgMgdl: Int
        public var targetMgdl: Int?
        public var correctionFactor: Int?
        public var insulinOnBoardUnits: Double?
        public var controlIQOn: Bool?
        public var bolusRunning: Bool?
        public var deliveringInsulin: Bool?
        public var startUpCalibration: Bool?

        public init(
            bgMgdl: Int, targetMgdl: Int?, correctionFactor: Int?, insulinOnBoardUnits: Double?, controlIQOn: Bool?,
            bolusRunning: Bool?, deliveringInsulin: Bool?, startUpCalibration: Bool?
        ) {
            self.bgMgdl = bgMgdl
            self.targetMgdl = targetMgdl
            self.correctionFactor = correctionFactor
            self.insulinOnBoardUnits = insulinOnBoardUnits
            self.controlIQOn = controlIQOn
            self.bolusRunning = bolusRunning
            self.deliveringInsulin = deliveringInsulin
            self.startUpCalibration = startUpCalibration
        }
    }
}

/// What follows a calibration the pump took.
public enum CalibrationFollowUp: Sendable, Hashable {
    /// The fingerstick is under 70 mg/dL: a notice, never a dose.
    case lowNotice
    /// A correction may help: Yes opens the bolus screen with the fingerstick as its glucose.
    case correctionOffer(CalibrationCorrectionOffer)
}

/// The correction offered after a calibration. It doses nothing: the bolus screen sizes and checks any dose, and the
/// user confirms it there, through the same path as every other bolus.
public struct CalibrationCorrectionOffer: Sendable, Hashable {
    /// The fingerstick, which the bolus screen starts with as its glucose.
    public let bgMgdl: Int
    /// The active insulin the offer was decided against, units.
    public let insulinOnBoardUnits: Double
    /// When the offer closes by itself.
    public let expiresAt: Date

    public init(bgMgdl: Int, insulinOnBoardUnits: Double, expiresAt: Date) {
        self.bgMgdl = bgMgdl
        self.insulinOnBoardUnits = insulinOnBoardUnits
        self.expiresAt = expiresAt
    }

    /// The offer is still open at `now`.
    public func isOpen(now: Date) -> Bool { now < expiresAt }
}

/// How a calibration went: the write's outcome, and the CGM status read after it.
public struct CGMCalibrationWrite: Sendable, Hashable {
    public let outcome: PumpWriteOutcome
    /// When the read after the write says the sensor started and was last calibrated; nil when nothing was sent or
    /// that read didn't come back whole. The words come from this, not from the app's copy, which hears of the read
    /// a moment later.
    public let after: PumpCGMSessionTimes?

    public init(outcome: PumpWriteOutcome, after: PumpCGMSessionTimes? = nil) {
        self.outcome = outcome
        self.after = after
    }
}

/// faBolus's words for calibrating the pump's CGM.
public enum CGMCalibrationCopy {
    public static let title = "Calibrate CGM"
    public static let entry = "Fingerstick BG"
    public static let send = "Calibrate"
    public static let footer =
        "Enter a blood glucose you've just measured with your meter. The pump hands it to the sensor, which adjusts "
        + "its readings toward it."
    public static let notOffered =
        "Calibrating needs the pump connected and a sensor session running that has finished warming up."
    public static let sending = "Sending to the pump…"

    /// A glucose in the user's unit, with its name: "132 mg/dL".
    public static func glucose(_ mgdl: Int, unit: GlucoseUnit) -> String {
        "\(unit.format(mgdl: mgdl)) \(ProfilesCopy.unitName(unit))"
    }

    public static func confirmTitle(_ mgdl: Int, unit: GlucoseUnit) -> String {
        "Calibrate with \(glucose(mgdl, unit: unit))?"
    }
    public static let confirmMessage =
        "The sensor's readings will move toward this value. Use a fingerstick taken just now."

    public static func invalid(unit: GlucoseUnit) -> String {
        "Enter a BG from \(unit.format(mgdl: CalculatorGlucose.minimum)) to "
            + "\(glucose(CalculatorGlucose.maximum, unit: unit))."
    }

    /// The pump took it. `lastCalibration` is the time the read after it reports, when it reported one.
    public static func taken(_ mgdl: Int, unit: GlucoseUnit, lastCalibration: String?) -> String {
        let sent = "The pump took \(glucose(mgdl, unit: unit)) as a calibration."
        return lastCalibration.map { "\(sent) It reports the last calibration \($0)." } ?? sent
    }
    public static let refused =
        "The pump didn't take the calibration, so the sensor's readings are as they were. Check the sensor and try "
        + "again later."
    public static let unconfirmed =
        "faBolus couldn't confirm the pump took the calibration. Check the sensor's readings before you use one "
        + "for a dose."
    public static let notSentBusy =
        "faBolus didn't send it: the pump is out of reach, the sensor isn't ready to calibrate, or a bolus or "
        + "another sensor change is under way. Try again once it's done."

    public static let lowTitle = "Your BG is low"
    public static func lowMessage(_ mgdl: Int, unit: GlucoseUnit) -> String {
        "The calibration went to the pump. \(glucose(mgdl, unit: unit)) is under "
            + "\(glucose(CGMCalibration.lowMgdl, unit: unit)): treat the low and check your BG again soon."
    }

    public static let offerTitle = "Correct with a bolus?"
    public static func offerMessage(_ offer: CalibrationCorrectionOffer, unit: GlucoseUnit) -> String {
        "Your fingerstick of \(glucose(offer.bgMgdl, unit: unit)) is above your target, with "
            + "\(formatUnits(offer.insulinOnBoardUnits)) of insulin on board. Open the bolus screen with this BG "
            + "filled in? You'll see the dose and confirm it there. This closes after 3 minutes."
    }
    public static let offerYes = "Open bolus"
    public static let offerNo = "Not now"
    public static let offerExpired = "The offer closed. Open the bolus screen yourself if you still want a correction."
}
