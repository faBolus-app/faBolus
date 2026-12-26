import Foundation
import faBolusCore

/// What faBolus puts in every record's `enteredBy` or `device`.
public let nightscoutAuthor = "faBolus"

/// A Nightscout treatment. The field names are Nightscout's, as NightscoutKit sends them.
public struct NightscoutTreatment: Encodable, Hashable, Sendable {
    public enum EventType: String, Encodable, Sendable {
        /// Every bolus, whatever it was for, as Loop sends them.
        case bolus = "Correction Bolus"
        case carbs = "Carb Correction"
        case tempBasal = "Temp Basal"
        case insulinChange = "Insulin Change"
        case siteChange = "Site Change"
        case sensorStart = "Sensor Start"
        /// The sensor in use, at its own start (`UploadBuilder.sensorChange`). Nightguard takes a sensor's age from this
        /// alone, and Nightscout from this or "Sensor Start".
        case sensorChange = "Sensor Change"
        case bgCheck = "BG Check"
        case exercise = "Exercise"
        /// Not one of Nightscout's own: it draws the name. tconnectsync sends it too.
        case sleep = "Sleep"
        case sensorStop = "Sensor Stop"
        /// What Control-IQ aims for in Exercise or Sleep, beside the record of the mode itself.
        case temporaryTarget = "Temporary Target"
        /// The rest are faBolus's own too. Nightscout draws each by its name, and counts none as insulin, a new site or a
        /// new sensor.
        case tubingFill = "Tubing Fill"
        case sensorJoin = "Sensor Join"
        case alarm = "Pump Alarm"
        case alert = "Pump Alert"
        case clockSet = "Pump Clock Change"
        case controlChange = "Control-IQ Change"
        case reminder = "Pump Reminder"
        case autoBolusRejected = "Control-IQ Bolus Rejected"
        case chargingStarted = "Pump Charging Started"
        case chargingStopped = "Pump Charging Stopped"
    }

    /// faBolus's own: what Control-IQ may do with the insulin from then on (`PumpMarker.Control`).
    public struct ControlChange: Encodable, Hashable, Sendable {
        public let state: String
        public let previous: String?
    }

    /// faBolus's own: how Exercise or Sleep began.
    public struct ModeStart: Encodable, Hashable, Sendable {
        /// `user` or `schedule`, of Sleep.
        public let startedBy: String?
        /// Of Exercise set to end by itself.
        public let plannedMinutes: Int?
    }

    /// faBolus's own: what the pump's calculator had for a bolus. Nightscout keeps it and shows none of it.
    public struct Calculator: Encodable, Hashable, Sendable {
        /// The pump's number for the bolus. The two parts of an extended one share it, and all that follows: it is about
        /// the whole bolus, once.
        public let bolus: Int
        /// mg/dL.
        public var glucose: Int?
        /// Grams. The site's carbs are a record of their own; these are never added to them.
        public var carbs: Double?
        public var insulinOnBoard: Double?
        /// Grams per unit.
        public var carbRatio: Double?
        /// mg/dL per unit.
        public var correctionFactor: Int?
        /// mg/dL.
        public var target: Int?
        public var foodUnits: Double?
        /// Below 0 when it takes from the food's.
        public var correctionUnits: Double?
        public var totalUnits: Double?
        public var overridden: Bool?
        public var correctionDeclined: Bool?
        /// Sent from a phone. One faBolus's calculator sized has all of the above; one dialed in units has no ratio,
        /// factor or target, nor the two above.
        public var fromPhone: Bool?
    }

    /// faBolus's own: which alarm, alert or reminder it was.
    public struct Notice: Encodable, Hashable, Sendable {
        /// `alarm`, `alert`, `malfunction`, `cgmAlert` or `reminder`.
        public let kind: String
        /// The pump's own number for it, within its kind.
        public let number: Int
        public let name: String?
        /// Absent unless someone answered it. Of a reminder, when it was dismissed.
        public let acknowledgedAt: String?
        /// Of a reminder that was put off.
        public let snoozedAt: String?
        /// Absent until the pump cleared it.
        public let clearedAt: String?
    }

    public let identifier: String
    public let eventType: EventType
    public internal(set) var createdAt: Date
    public var insulin: Double?
    public var programmed: Double?
    public var automatic: Bool?
    public var carbs: Double?
    /// Minutes.
    public var duration: Double?
    /// U/h, delivered. Nightscout draws `absolute`; other apps read `rate`.
    public var absolute: Double?
    /// Who set a basal rate (`DeliveryChange.Source`). `automatic` says the same as Loop does, for other apps.
    public var rateSource: String?
    /// faBolus's own: why insulin stopped, or a bolus ended short (`StopReason`).
    public var stopReason: String?
    /// A fingerstick, mg/dL.
    public var glucose: Int?
    public var reason: String?
    public var notes: String?
    public var calculator: Calculator?
    public var pumpNotice: Notice?
    public var controlIQChange: ControlChange?
    public var modeStart: ModeStart?
    /// Units put in the cartridge, or pushed through the tubing or the cannula. Never `insulin`: none of it was given.
    public var filledUnits: Double?
    /// How far the pump's clock moved, back when negative.
    public var movedBySeconds: Int?
    /// Of a temporary target, mg/dL.
    public var target: ClosedRange<Double>?

    public init(identifier: String, eventType: EventType, createdAt: Date) {
        self.identifier = identifier
        self.eventType = eventType
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case identifier, eventType, enteredBy, insulin, programmed, automatic, carbs, duration, absolute, rate, temp
        case rateSource, stopReason, reason, notes, glucose, glucoseType, units, calculator, pumpNotice
        case controlIQChange, modeStart, filledUnits, movedBySeconds, targetTop, targetBottom
        case createdAt = "created_at"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(identifier, forKey: .identifier)
        try c.encode(eventType, forKey: .eventType)
        try c.encode(NightscoutTime.text(createdAt), forKey: .createdAt)
        try c.encode(nightscoutAuthor, forKey: .enteredBy)
        try c.encodeIfPresent(insulin, forKey: .insulin)
        try c.encodeIfPresent(programmed, forKey: .programmed)
        try c.encodeIfPresent(automatic, forKey: .automatic)
        try c.encodeIfPresent(carbs, forKey: .carbs)
        try c.encodeIfPresent(duration, forKey: .duration)
        if let absolute {
            try c.encode(absolute, forKey: .absolute)
            try c.encode(absolute, forKey: .rate)
            try c.encode("absolute", forKey: .temp)
        }
        try c.encodeIfPresent(rateSource, forKey: .rateSource)
        try c.encodeIfPresent(stopReason, forKey: .stopReason)
        if let glucose {
            try c.encode(glucose, forKey: .glucose)
            try c.encode("Finger", forKey: .glucoseType)
            try c.encode("mg/dl", forKey: .units)
        }
        if let target {
            try c.encode(target.upperBound, forKey: .targetTop)
            try c.encode(target.lowerBound, forKey: .targetBottom)
            try c.encode("mg/dl", forKey: .units)
        }
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(calculator, forKey: .calculator)
        try c.encodeIfPresent(pumpNotice, forKey: .pumpNotice)
        try c.encodeIfPresent(controlIQChange, forKey: .controlIQChange)
        try c.encodeIfPresent(modeStart, forKey: .modeStart)
        try c.encodeIfPresent(filledUnits, forKey: .filledUnits)
        try c.encodeIfPresent(movedBySeconds, forKey: .movedBySeconds)
    }
}

/// A Nightscout CGM reading.
public struct NightscoutEntry: Encodable, Hashable, Sendable {
    /// Nightscout shows 39 as LOW and anything over 400 as HIGH; below 39 it takes a value for a sensor's error code.
    public static let low = GlucoseOutOfRange.low.historyMgdl
    public static let high = GlucoseOutOfRange.high.historyMgdl

    public let mgdl: Int
    public let date: Date
    /// The pump's own arrow, never one worked out from the readings.
    public let direction: String?
    /// Where the reading came from, which Nightscout shows with it.
    let device: String

    /// A value outside the sensor's range becomes Nightscout's LOW or HIGH.
    public init(mgdl: Int, date: Date, trend: GlucoseTrend? = nil, fromBackup: Bool = false) {
        self.mgdl = min(max(mgdl, Self.low), Self.high)
        self.date = date
        direction = trend?.nightscoutDirection
        device = fromBackup ? "\(nightscoutAuthor) backup CGM" : nightscoutAuthor
    }

    private enum CodingKeys: String, CodingKey { case type, sgv, date, dateString, device, direction }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("sgv", forKey: .type)
        try c.encode(mgdl, forKey: .sgv)
        try c.encode(NightscoutTime.milliseconds(date), forKey: .date)
        try c.encode(NightscoutTime.text(date), forKey: .dateString)
        try c.encode(device, forKey: .device)
        try c.encodeIfPresent(direction, forKey: .direction)
    }
}

enum NightscoutTime {
    /// The time to the millisecond, as `text` gives it, so a reading's two times agree: Nightscout tells readings
    /// apart by theirs.
    static func milliseconds(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded()) }

    static func text(_ date: Date) -> String {
        let ms = milliseconds(date)
        let seconds = (Double(ms) / 1000).rounded(.down)
        let whole = Date(timeIntervalSince1970: seconds).formatted(.iso8601).dropLast()
        return "\(whole)" + String(format: ".%03dZ", ms - Int(seconds) * 1000)
    }
}
