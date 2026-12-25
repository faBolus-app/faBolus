import Foundation
import StatusContent
import faBolusCore

/// A reading the watch got for itself, for when the iPhone can't bring one. It is only ever shown: a
/// bolus is worked out from what the phone sent, and starts only while the phone answers.
public struct OwnReading: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable {
        /// Dexcom Share, over the internet.
        case share
        /// The sensor, over Bluetooth.
        case sensor

        /// Beside the reading's age.
        public var name: String { self == .share ? "Dexcom" : "Sensor" }
    }

    public var source: Source
    public var glucose: Observed<PumpGlucose>
    /// The readings before it from the same source, oldest first, for the chart.
    public var earlier: [StatusSnapshot.Point] = []

    /// How many readings to ask for: the chart's three hours.
    public static let chartCount = 36

    /// Dexcom reports below 40 as 39 and above 400 as 401. Anything else out of range is no reading.
    public init?(mgdl: Int, trend: GlucoseTrend?, measuredAt: Date, receivedAt: Date, source: Source = .share) {
        let outOfRange: GlucoseOutOfRange?
        switch mgdl {
        case GlucosePlausibility.minimum - 1: outOfRange = .low
        case GlucosePlausibility.maximum + 1: outOfRange = .high
        default:
            guard GlucosePlausibility.isPlausible(mgdl: mgdl) else { return nil }
            outOfRange = nil
        }
        self.source = source
        glucose = Observed(
            PumpGlucose(mgdl: mgdl, trend: trend, outOfRange: outOfRange), measuredAt: measuredAt,
            receivedAt: receivedAt, source: .glucoseSource(id: "watch-\(source.rawValue)"))
        guard glucose.hasValidTime else { return nil }
    }

    /// What the phone last said, with this reading in place of its own when that is no longer current and this is newer.
    /// Everything else in it stays the phone's, and ages as it did.
    public static func fill(_ phone: StatusSnapshot?, with own: OwnReading?, at now: Date) -> StatusSnapshot? {
        guard let own, own.glucose.age(now: now) != nil else { return phone }
        if let phone, let glucose = phone.glucose {
            if case .current = phone.glucosePresentation(asOf: now) { return phone }
            let newer = own.glucose.agedFrom.timeIntervalSince(glucose.agedFrom)
            // The phone's time for the same reading may differ by a moment.
            guard newer >= PumpState.sameReadingSlack else { return phone }
        }
        var out = phone ?? StatusSnapshot(publishedAt: .distantPast)
        out.glucose = own.glucose
        out.glucoseSourceName = own.source.name
        // The chart goes on from the phone's last reading.
        let last = out.recent.last?.t ?? .distantPast
        out.recent += (own.earlier + [.init(t: own.glucose.agedFrom, mgdl: own.glucose.value.mgdl)])
            .filter { $0.t.timeIntervalSince(last) >= PumpState.sameReadingSlack }
        return out
    }
}

extension OwnReading {
    /// Whether the watch face should be drawn again for `next`: at once when it comes from somewhere else, for another range
    /// or for a big change, as the phone sends it, and otherwise a few times an hour.
    public static func isDue(_ next: StatusSnapshot?, after last: (snapshot: StatusSnapshot, at: Date)?, now: Date)
        -> Bool
    {
        guard let last, let next else { return next != nil || last != nil }
        if next.glucoseSourceName != last.snapshot.glucoseSourceName { return true }
        guard let new = next.glucose?.value.mgdl, let old = last.snapshot.glucose?.value.mgdl else { return true }
        if GlucoseRange.classify(new) != GlucoseRange.classify(old) || abs(new - old) >= 20 { return true }
        let moved = next.glucose?.agedFrom != last.snapshot.glucose?.agedFrom
        return moved && abs(now.timeIntervalSince(last.at)) >= 15 * 60
    }
}

/// The last one, in the App Group, where the complications read it.
public struct OwnReadingStore: @unchecked Sendable {
    private static let key = "ownReading.v1"
    // UserDefaults is thread-safe.
    private let defaults: UserDefaults?

    public init(defaults: UserDefaults? = UserDefaults(suiteName: StatusSnapshotStore.appGroupID)) {
        self.defaults = defaults
    }

    public func load() -> OwnReading? {
        defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(OwnReading.self, from: $0) }
    }

    public func save(_ reading: OwnReading?) {
        guard let reading, let data = try? JSONEncoder().encode(reading) else {
            defaults?.removeObject(forKey: Self.key)
            return
        }
        defaults?.set(data, forKey: Self.key)
    }
}
