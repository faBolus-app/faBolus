import Foundation
import faBolusCore

/// The CGM sensor's state, in the fields Nightscout shows in its CGM box. They were made for xdrip-js, whose name they
/// carry, and the site takes them from any app. A site shows the box once `xdripjs` is in its `ENABLE`.
public struct NightscoutSensor: Encodable, Hashable, Sendable {
    /// What the user reads elsewhere in faBolus, worded there.
    public struct Details: Hashable, Sendable {
        public var started: Date?
        public var lastCalibration: Date?
        /// These two go in the pump's box: the CGM's has no place for the first and a voltage for the second.
        public var timeLeft: String?
        public var transmitterBattery: String?
        /// A G6's. `nil` unless its own switch is on.
        public var transmitterID: String?

        public init(
            started: Date? = nil, lastCalibration: Date? = nil, timeLeft: String? = nil,
            transmitterBattery: String? = nil, transmitterID: String? = nil
        ) {
            self.started = started
            self.lastCalibration = lastCalibration
            self.timeLeft = timeLeft
            self.transmitterBattery = transmitterBattery
            self.transmitterID = transmitterID
        }
    }

    /// When the pump gave the state.
    public let at: Date
    /// Dexcom's number for the state. Nightscout marks every one but 6, and hides the sensor's age at 1.
    let code: Int
    let state: String
    let details: Details

    /// `nil` when the pump hasn't said lately. The site then keeps the last state for a day, with its age.
    public init?(_ pump: PumpState, details: Details, freshness: FreshnessThresholds, now: Date) {
        // The session comes with the settings reads, minutes apart, and the screen's state with every status read: a
        // warm-up it shows since then is a sensor started since then.
        let shown = pump.cgmDisplay, screen = shown?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)
        if let session = pump.cgmSessionRunning,
            session.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now) == false,
            screen?.state != .warmingUp || shown.map({ $0.agedFrom <= session.agedFrom }) ?? true
        {
            (code, state) = (1, "Stopped")
            at = min(session.agedFrom, now)
        } else {
            guard let shown, let screen else { return nil }
            (code, state) = Self.known(screen.state)
            at = min(shown.agedFrom, now)
        }
        self.details = details
    }

    private static func known(_ state: PumpCGMState) -> (Int, String) {
        switch state {
        case .noError, .low, .high: (6, "OK")
        case .warmingUp: (2, "Warming up")
        case .calibrate: (7, "Needs calibration")
        case .calibrationError: (8, "Calibration error")
        case .sensorFailed: (11, "Sensor failed")
        case .replaceSensor: (11, "Replace sensor")
        case .restartSensor: (11, "Restart sensor")
        case .replaceTransmitter: (0, "Replace transmitter")
        case .outOfRange: (0, "Out of range")
        case .noReading: (0, "No reading")
        // Sent all the same: without it the site would go on showing the state before.
        case .unknown: (0, "Unknown")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, state, stateString, stateStringShort, sessionStart, lastCalibrationDate, txId, txStatusString
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // Numbers: the site sorts by the difference between two of these.
        try c.encode(NightscoutTime.milliseconds(at), forKey: .timestamp)
        try c.encode(code, forKey: .state)
        try c.encode(state, forKey: .stateString)
        try c.encode(state, forKey: .stateStringShort)
        try c.encodeIfPresent(details.started.map(NightscoutTime.milliseconds), forKey: .sessionStart)
        try c.encodeIfPresent(details.lastCalibration.map(NightscoutTime.milliseconds), forKey: .lastCalibrationDate)
        try c.encodeIfPresent(details.transmitterID, forKey: .txId)
        try c.encodeIfPresent(details.transmitterBattery, forKey: .txStatusString)
    }
}

/// The iPhone's own battery.
public struct PhoneBattery: Hashable, Sendable {
    public let percent: Int
    public let isCharging: Bool

    /// `level` is from 0 to 1; anything below is a phone that didn't say. Nightscout takes 0 % for no battery at all,
    /// so an almost empty one is 1.
    public init?(level: Float, isCharging: Bool) {
        guard level >= 0, level <= 1 else { return nil }
        percent = max(1, Int((level * 100).rounded()))
        self.isCharging = isCharging
    }
}
