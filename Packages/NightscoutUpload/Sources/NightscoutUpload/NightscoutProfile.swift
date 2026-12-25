import CryptoKit
import Foundation
import faBolusCore

/// The pump's active profile, as a Nightscout profile record. Nightscout keeps every one sent and uses the newest, so
/// one is sent only when `fingerprint` differs from the last.
public struct NightscoutProfile: Encodable, Hashable, Sendable {
    /// Why the pump's profile can't be sent as it is.
    public enum Problem: Error, Hashable, Sendable {
        /// The pump marks a value unset, or the profile doesn't start at midnight.
        case incomplete
        /// The pump's clock isn't on this phone's time, so its segments would be drawn at the wrong hours.
        case clocksDiffer
    }

    struct Segment: Codable, Hashable, Sendable {
        let startMinute: Int
        let basal: Double
        let carbRatio: Double
        let sensitivity: Int
        let target: Int
    }

    /// A profile the pump holds and isn't using.
    public struct Other: Codable, Hashable, Sendable {
        let name: String
        let insulinDuration: Double
        let segments: [Segment]

        /// `nil` for one with a value that isn't set: the rest can go without it.
        init?(_ profile: PersonalProfile) {
            guard let segments = try? NightscoutProfile.segments(profile.segments), profile.insulinDurationMinutes > 0
            else { return nil }
            name = NightscoutProfile.name(profile.name)
            insulinDuration = Double(profile.insulinDurationMinutes) / 60
            self.segments = segments
        }
    }

    public let name: String
    public let from: Date
    /// `nil` when they aren't to be sent.
    public internal(set) var settings: Settings?
    /// The pump's other profiles; `nil` when they haven't been read, or aren't to be sent.
    public internal(set) var others: [Other]?
    let timeZone: String
    /// Hours.
    let insulinDuration: Double
    let segments: [Segment]

    /// How far apart the pump's clock and the phone's may be: a drift, not another time zone.
    static let clockTolerance: TimeInterval = 10 * 60

    public init(
        _ profile: InsulinDeliveryProfile, settings: Settings? = nil, others: [PersonalProfile]? = nil,
        timeZone: TimeZone, from: Date
    ) throws(Problem) {
        guard profile.insulinDurationMinutes > 0 else { throw .incomplete }
        segments = try Self.segments(profile.segments)
        // Both clocks count from the same local midnight, so the offset is the phone's own zone when they agree.
        guard abs(profile.wallClockOffset - TimeInterval(timeZone.secondsFromGMT(for: from))) <= Self.clockTolerance
        else { throw .clocksDiffer }
        self.settings = settings
        // By the pump's ID: a list read before the active one changed calls another active.
        self.others = others?.filter { $0.profileID != profile.profileID }.compactMap(Other.init)
        name = Self.name(profile.name)
        self.timeZone = timeZone.identifier
        self.from = from
        insulinDuration = Double(profile.insulinDurationMinutes) / 60
    }

    private static func name(_ name: String) -> String { name.isEmpty ? "Pump" : name }

    private static func segments(_ held: [InsulinDeliveryProfile.Segment]) throws(Problem) -> [Segment] {
        guard held.first?.startMinute == 0 else { throw .incomplete }
        var segments: [Segment] = []
        for s in held {
            guard let basal = s.basalUnitsPerHour.flatMap(UploadBuilder.amount), let ratio = s.carbRatio, ratio > 0,
                ratio.isFinite, let sensitivity = s.insulinSensitivity, sensitivity > 0, let target = s.targetMgdl,
                target > 0
            else { throw .incomplete }
            segments.append(
                Segment(
                    startMinute: s.startMinute, basal: basal, carbRatio: (ratio * 1000).rounded() / 1000,
                    sensitivity: sensitivity, target: target))
        }
        return segments
    }

    /// Changes when anything but the time it was sent from does.
    public var fingerprint: String {
        func text(_ segments: [Segment]) -> [String] {
            segments.map { "\($0.startMinute),\($0.basal),\($0.carbRatio),\($0.sensitivity),\($0.target)" }
        }
        // As it was before there were settings when there are none, so an update sends no profile again.
        let more = settings.map { s in
            let iq = s.controlIQ.map {
                "\($0.enabled),\($0.weight ?? 0)\($0.weightUnits ?? ""),\($0.totalDailyInsulin ?? 0)"
            }
            return ["\(s.maxBolus ?? -1),\(s.maxBasal ?? -1),\(iq ?? "")"] + (s.more.map { [$0] } ?? [])
        }
        let rest = others.map { $0.flatMap { [$0.name, "\($0.insulinDuration)"] + text($0.segments) } }
        let whole = [name, timeZone, "\(insulinDuration)"] + text(segments) + (more ?? []) + (rest ?? [])
        let data = Data(whole.joined(separator: "|").utf8)
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private struct Value<Amount: Encodable>: Encodable {
        let time: String
        let timeAsSeconds: Int
        let value: Amount
    }

    private struct Store: Encodable {
        let dia: Double
        let timezone: String
        let units = "mg/dl"
        let basal: [Value<Double>]
        let carbratio: [Value<Double>]
        let sens: [Value<Int>]
        let target_low: [Value<Int>]
        let target_high: [Value<Int>]
    }

    private enum CodingKeys: String, CodingKey {
        case defaultProfile, startDate, mills, units, enteredBy, store, pumpSettings
    }

    public func encode(to encoder: any Encoder) throws {
        func values<Amount: Encodable>(_ segments: [Segment], _ amount: (Segment) -> Amount) -> [Value<Amount>] {
            segments.map {
                Value(
                    time: String(format: "%02d:%02d", $0.startMinute / 60, $0.startMinute % 60),
                    timeAsSeconds: $0.startMinute * 60, value: amount($0))
            }
        }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .defaultProfile)
        try c.encode(NightscoutTime.text(from), forKey: .startDate)
        try c.encode(NightscoutTime.milliseconds(from), forKey: .mills)
        try c.encode("mg/dl", forKey: .units)
        try c.encode(nightscoutAuthor, forKey: .enteredBy)
        func store(_ hours: Double, _ s: [Segment]) -> Store {
            Store(
                dia: hours, timezone: timeZone, basal: values(s, \.basal), carbratio: values(s, \.carbRatio),
                sens: values(s, \.sensitivity), target_low: values(s, \.target), target_high: values(s, \.target))
        }
        var stores = [name: store(insulinDuration, segments)]
        for other in others ?? [] {
            // The pump may have two of one name, and the site keeps them by it.
            var name = other.name, count = 1
            while stores[name] != nil {
                count += 1
                name = "\(other.name) (\(count))"
            }
            stores[name] = store(other.insulinDuration, other.segments)
        }
        try c.encode(stores, forKey: .store)
        try c.encodeIfPresent(settings, forKey: .pumpSettings)
    }
}
