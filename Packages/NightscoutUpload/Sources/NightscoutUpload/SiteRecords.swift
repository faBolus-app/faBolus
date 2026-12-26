import Foundation

/// A treatment as the site holds it, whoever sent it: only what shows whose it is and what it would double.
public struct SiteTreatment: Hashable, Sendable {
    public let identifier: String?
    public let eventType: String
    public let date: Date
    /// When what it says was over: of a basal rate, or an extended bolus.
    public let end: Date
    public let insulin: Double
    public let carbs: Double
    /// It says how fast insulin went in, for as long as it lasts.
    public let isBasal: Bool

    public init(
        identifier: String?, eventType: String, date: Date, end: Date? = nil, insulin: Double = 0, carbs: Double = 0,
        isBasal: Bool = false
    ) {
        self.identifier = identifier
        self.eventType = eventType
        self.date = date
        self.end = max(end ?? date, date)
        self.insulin = insulin
        self.carbs = carbs
        self.isBasal = isBasal
    }

    /// Sent a second time, it would add insulin or carbs that never were.
    var isDose: Bool { insulin != 0 || carbs != 0 || isBasal }

    /// One from the site's answer. `nil` for one with no time that is no dose. A dose with no time, or an amount that can't
    /// be read, throws: nothing may be sent beside what isn't understood.
    init?(_ json: [String: Any]) throws(NightscoutFailure) {
        func amount(_ key: String) throws(NightscoutFailure) -> Double {
            switch json[key] {
            case nil, is NSNull: return 0
            case let number as NSNumber: return number.doubleValue
            case let text as String:
                let text = text.trimmingCharacters(in: .whitespaces)
                if text.isEmpty { return 0 }
                guard let number = Double(text), number.isFinite else { throw .unclear }
                return number
            default: throw .unclear
            }
        }
        let type = json["eventType"] as? String ?? ""
        let given = try amount("insulin"), entered = try amount("enteredinsulin")
        let insulin = abs(given) >= abs(entered) ? given : entered
        let carbs = try amount("carbs"), minutes = try amount("duration")
        var hasRate = false
        for key in ["absolute", "rate", "relative", "percent"] where try amount(key) != 0 { hasRate = true }
        let isBasal = type.localizedCaseInsensitiveContains("temp basal") || hasRate
        let isDose = insulin != 0 || carbs != 0 || isBasal
        guard let date = NightscoutTime.date(json["created_at"]) ?? NightscoutTime.date(json["timestamp"]) else {
            if isDose { throw .unclear }
            return nil
        }
        // A year is longer than any basal rate, and keeps the sum a time.
        let lasts = min(max(minutes, 0), 366 * 1440) * 60
        self.init(
            identifier: json["identifier"] as? String, eventType: type, date: date,
            end: isDose ? date.addingTimeInterval(lasts) : nil, insulin: insulin, carbs: carbs, isBasal: isBasal)
    }
}

/// What a site holds of some stretch of time, all of it.
public struct SiteRecords: Sendable, Equatable {
    public var treatments: [SiteTreatment]
    /// The times of its CGM readings.
    public var readings: [Date]

    public init(treatments: [SiteTreatment] = [], readings: [Date] = []) {
        self.treatments = treatments
        self.readings = readings
    }

    /// How much is asked for at once: Nightscout reads it all into its memory.
    static let step: TimeInterval = 3 * 86_400

    /// Everything from `start` until `end`. Throws unless every part of it came.
    static func read(
        _ api: any NightscoutAPI, from start: Date, to end: Date
    ) async throws(NightscoutFailure) -> SiteRecords {
        var found = SiteRecords(), from = start
        while from < end {
            guard !Task.isCancelled else { throw .cancelled }
            let to = min(from.addingTimeInterval(step), end)
            found.treatments += try await api.treatments(from: from, to: to)
            found.readings += try await api.readings(from: from, to: to)
            from = to
        }
        return found
    }
}

extension NightscoutTime {
    /// A time as Nightscout or another app writes it: text with a zone, or milliseconds.
    static func date(_ value: Any?) -> Date? {
        if let ms = value as? NSNumber { return Date(timeIntervalSince1970: ms.doubleValue / 1000) }
        guard let text = value as? String else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}
