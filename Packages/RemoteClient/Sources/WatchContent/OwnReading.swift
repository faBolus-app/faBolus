import Foundation
import StatusContent
import faBolusCore

/// A reading the watch fetched for itself from Dexcom Share, for when the iPhone can't bring one. It is only ever shown: a
/// bolus is worked out from what the phone sent, and starts only while the phone answers.
public struct OwnReading: Codable, Sendable, Equatable {
    public static let sourceName = "Dexcom"
    public var glucose: Observed<PumpGlucose>

    /// Share reports below 40 as 39 and above 400 as 401. Anything else out of range is no reading.
    public init?(mgdl: Int, trend: GlucoseTrend?, measuredAt: Date, receivedAt: Date) {
        let outOfRange: GlucoseOutOfRange?
        switch mgdl {
        case GlucosePlausibility.minimum - 1: outOfRange = .low
        case GlucosePlausibility.maximum + 1: outOfRange = .high
        default:
            guard GlucosePlausibility.isPlausible(mgdl: mgdl) else { return nil }
            outOfRange = nil
        }
        glucose = Observed(
            PumpGlucose(mgdl: mgdl, trend: trend, outOfRange: outOfRange), measuredAt: measuredAt,
            receivedAt: receivedAt, source: .glucoseSource(id: "dexcom-share"))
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
        out.glucoseSourceName = sourceName
        return out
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
