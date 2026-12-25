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
        case bgCheck = "BG Check"
        case exercise = "Exercise"
        /// Not one of Nightscout's own: it draws the name. tconnectsync sends it too.
        case sleep = "Sleep"
    }

    public let identifier: String
    public let eventType: EventType
    public let createdAt: Date
    public var insulin: Double?
    public var programmed: Double?
    public var automatic: Bool?
    public var carbs: Double?
    /// Minutes.
    public var duration: Double?
    /// U/h, delivered. Nightscout draws `absolute`; other apps read `rate`.
    public var absolute: Double?
    /// A fingerstick, mg/dL.
    public var glucose: Int?
    public var reason: String?
    public var notes: String?

    public init(identifier: String, eventType: EventType, createdAt: Date) {
        self.identifier = identifier
        self.eventType = eventType
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case identifier, eventType, enteredBy, insulin, programmed, automatic, carbs, duration, absolute, rate, temp
        case reason, notes, glucose, glucoseType, units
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
        if let glucose {
            try c.encode(glucose, forKey: .glucose)
            try c.encode("Finger", forKey: .glucoseType)
            try c.encode("mg/dl", forKey: .units)
        }
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(notes, forKey: .notes)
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
