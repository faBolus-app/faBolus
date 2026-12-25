import Foundation
import faBolusCore

/// The state now of the pump, its sensor and the phone, as Nightscout's `devicestatus`. Only the latest is ever sent,
/// never one saved for later.
public struct NightscoutStatus: Encodable, Hashable, Sendable {
    public let at: Date
    public let pump: Pump?
    public let sensor: NightscoutSensor?
    public let phone: PhoneBattery?

    public struct Pump: Hashable, Sendable {
        public let at: Date
        public let model: String?
        public let insulinOnBoard: Double?
        public let reservoirUnits: Double?
        public let batteryPercent: Int?
        /// `nil` when neither what basal nor what a bolus is doing is known.
        public let isSuspended: Bool?
        public let isBolusing: Bool?
        /// Lines the site adds to the pump's box as they are, by their label.
        public let lines: [String: String]

        /// `nil` when nothing in `state` is recent enough to say. A value past its window is left out: the site would
        /// show it as the pump's state now. The time is the oldest of the values sent, so none looks newer than it is.
        /// The lines have no part in that: they come from the settings reads, minutes apart.
        init?(
            _ state: PumpState, sendsMode: Bool, sensor: NightscoutSensor.Details?, freshness: FreshnessThresholds,
            now: Date
        ) {
            var times: [Date] = []
            func fresh<Value>(_ observed: Observed<Value>?, _ window: TimeInterval) -> Value? {
                guard let observed, let value = observed.valueIfFresh(within: window, now: now) else { return nil }
                times.append(min(observed.agedFrom, now))
                return value
            }
            let window = freshness.pumpStatusStaleAfter
            insulinOnBoard = fresh(state.insulinOnBoard, freshness.insulinOnBoardStaleAfter)
                .flatMap(UploadBuilder.amount)
            reservoirUnits = fresh(state.reservoirUnits, window).flatMap(UploadBuilder.amount)
            let battery = fresh(state.battery, window)
            batteryPercent = battery?.percent
            isSuspended = fresh(state.basalDeliveryState, window)?.isSuspended
            isBolusing = fresh(state.bolusState, window).map { $0 != .noBolus }
            guard insulinOnBoard != nil || reservoirUnits != nil || batteryPercent != nil || isSuspended != nil,
                let oldest = times.min()
            else { return nil }
            at = oldest
            model = state.model == .unknown ? nil : state.model.displayName

            var lines: [String: String] = [:]
            lines["Charging"] = battery?.isCharging.map { $0 ? "Yes" : "No" }
            if let controlIQ = state.controlIQ?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now) {
                lines["Control-IQ"] = controlIQ.isEnabled ? "On" : "Off"
                if sendsMode {
                    switch controlIQ.activity {
                    case .sleep: lines["Mode"] = ControlIQActivityCopy.name(.sleep)
                    case .exercise: lines["Mode"] = ControlIQActivityCopy.name(.exercise)
                    case .normal: break
                    }
                }
            }
            // The site puts a line into its page as it is, and "<" starts a tag there.
            lines["Sensor time left"] = sensor?.timeLeft?.replacingOccurrences(of: "<", with: "under")
            lines["Transmitter battery"] = sensor?.transmitterBattery
            self.lines = lines
        }
    }

    /// `state` is `nil` when the pump's state isn't sent, and `sensor` when the sensor's isn't. `nil` when there is
    /// nothing recent of any of the three.
    public init?(
        _ state: PumpState?, sendsMode: Bool = false, sensor: NightscoutSensor? = nil, phone: PhoneBattery? = nil,
        freshness: FreshnessThresholds, now: Date
    ) {
        pump = state.flatMap {
            Pump($0, sendsMode: sendsMode, sensor: sensor?.details, freshness: freshness, now: now)
        }
        self.sensor = sensor
        self.phone = phone
        // The phone's battery is from now, and the pump's part and the sensor's have times of their own. Dated by the
        // pump's values it would wait for newer ones, which don't come while the pump is out of reach.
        guard let time = phone == nil ? pump?.at ?? sensor?.at : now else { return nil }
        at = time
    }

    private enum CodingKeys: String, CodingKey {
        case device, pump, uploader, isCharging
        case createdAt = "created_at"
        case sensor = "xdripjs"
    }
    private enum PumpKeys: String, CodingKey {
        case clock, manufacturer, model, iob, reservoir, battery, status, extended
    }
    private enum ValueKeys: String, CodingKey { case iob, timestamp, percent, status, bolusing, suspended, battery }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(nightscoutAuthor, forKey: .device)
        try c.encode(NightscoutTime.text(at), forKey: .createdAt)
        if let phone {
            var uploader = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .uploader)
            try uploader.encode(phone.percent, forKey: .battery)
            try c.encode(phone.isCharging, forKey: .isCharging)
        }
        try c.encodeIfPresent(sensor, forKey: .sensor)
        guard let state = pump else { return }
        let time = NightscoutTime.text(state.at)
        var pump = c.nestedContainer(keyedBy: PumpKeys.self, forKey: .pump)
        try pump.encode(time, forKey: .clock)
        try pump.encode("Tandem", forKey: .manufacturer)
        try pump.encodeIfPresent(state.model, forKey: .model)
        if let insulinOnBoard = state.insulinOnBoard {
            var iob = pump.nestedContainer(keyedBy: ValueKeys.self, forKey: .iob)
            try iob.encode(insulinOnBoard, forKey: .iob)
            try iob.encode(time, forKey: .timestamp)
        }
        try pump.encodeIfPresent(state.reservoirUnits, forKey: .reservoir)
        if let batteryPercent = state.batteryPercent {
            var battery = pump.nestedContainer(keyedBy: ValueKeys.self, forKey: .battery)
            try battery.encode(batteryPercent, forKey: .percent)
        }
        // Nightscout reads a status with neither flag as "normal", so an unknown one isn't sent.
        if let isSuspended = state.isSuspended {
            var status = pump.nestedContainer(keyedBy: ValueKeys.self, forKey: .status)
            try status.encode(
                isSuspended ? "suspended" : state.isBolusing == true ? "bolusing" : "normal", forKey: .status)
            try status.encode(state.isBolusing ?? false, forKey: .bolusing)
            try status.encode(isSuspended, forKey: .suspended)
        }
        if !state.lines.isEmpty { try pump.encode(state.lines, forKey: .extended) }
    }
}
