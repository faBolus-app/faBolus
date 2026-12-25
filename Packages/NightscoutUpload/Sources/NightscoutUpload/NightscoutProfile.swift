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

    struct Segment: Hashable, Sendable {
        let startMinute: Int
        let basal: Double
        let carbRatio: Double
        let sensitivity: Int
        let target: Int
    }

    /// faBolus's own: the pump's settings beyond the profile, in the profile's record so the site keeps each change with
    /// its date. Nightscout shows none of it.
    public struct Settings: Codable, Hashable, Sendable {
        public struct ControlIQ: Codable, Hashable, Sendable {
            public let enabled: Bool
            public let weight: Int?
            /// `lb` or `kg`.
            public let weightUnits: String?
            /// Units.
            public let totalDailyInsulin: Int?
        }

        /// Units.
        public var maxBolus: Double?
        /// U/h.
        public var maxBasal: Double?
        public var controlIQ: ControlIQ?

        public init(_ state: PumpState) {
            maxBolus = (state.maxBolusUnits?.value ?? state.bolusCalculator?.value.maxBolusUnits)
                .flatMap(UploadBuilder.amount)
            maxBasal = (state.maxBasalUnitsPerHour?.value).flatMap(UploadBuilder.amount)
            controlIQ = (state.controlIQSettings?.value).map {
                let weighs = $0.weight > 0
                return ControlIQ(
                    enabled: $0.enabled, weight: weighs ? $0.weight : nil,
                    weightUnits: weighs ? ($0.weightUnitRaw == 2 ? "kg" : "lb") : nil,
                    totalDailyInsulin: $0.totalDailyInsulinUnits)
            }
        }

        /// The pump's settings are read one by one after a launch. What hasn't been read yet is as it was last sent,
        /// or each launch would add profiles to the site.
        func filling(from sent: Settings?) -> Settings {
            var whole = self
            whole.maxBolus = maxBolus ?? sent?.maxBolus
            whole.maxBasal = maxBasal ?? sent?.maxBasal
            whole.controlIQ = controlIQ ?? sent?.controlIQ
            return whole
        }

        var isEmpty: Bool { maxBolus == nil && maxBasal == nil && controlIQ == nil }
    }

    public let name: String
    public let from: Date
    /// `nil` when they aren't to be sent.
    public internal(set) var settings: Settings?
    let timeZone: String
    /// Hours.
    let insulinDuration: Double
    let segments: [Segment]

    /// How far apart the pump's clock and the phone's may be: a drift, not another time zone.
    static let clockTolerance: TimeInterval = 10 * 60

    public init(
        _ profile: InsulinDeliveryProfile, settings: Settings? = nil, timeZone: TimeZone, from: Date
    ) throws(Problem) {
        guard profile.segments.first?.startMinute == 0, profile.insulinDurationMinutes > 0 else { throw .incomplete }
        // Both clocks count from the same local midnight, so the offset is the phone's own zone when they agree.
        guard abs(profile.wallClockOffset - TimeInterval(timeZone.secondsFromGMT(for: from))) <= Self.clockTolerance
        else { throw .clocksDiffer }
        var segments: [Segment] = []
        for s in profile.segments {
            guard let basal = s.basalUnitsPerHour.flatMap(UploadBuilder.amount), let ratio = s.carbRatio, ratio > 0,
                ratio.isFinite, let sensitivity = s.insulinSensitivity, sensitivity > 0, let target = s.targetMgdl,
                target > 0
            else { throw .incomplete }
            segments.append(
                Segment(
                    startMinute: s.startMinute, basal: basal, carbRatio: (ratio * 1000).rounded() / 1000,
                    sensitivity: sensitivity, target: target))
        }
        self.segments = segments
        self.settings = settings
        name = profile.name.isEmpty ? "Pump" : profile.name
        self.timeZone = timeZone.identifier
        self.from = from
        insulinDuration = Double(profile.insulinDurationMinutes) / 60
    }

    /// Changes when anything but the time it was sent from does.
    public var fingerprint: String {
        let values = segments.map { "\($0.startMinute),\($0.basal),\($0.carbRatio),\($0.sensitivity),\($0.target)" }
        // As it was before there were settings when there are none, so an update sends no profile again.
        let more = settings.map { s in
            let iq = s.controlIQ.map {
                "\($0.enabled),\($0.weight ?? 0)\($0.weightUnits ?? ""),\($0.totalDailyInsulin ?? 0)"
            }
            return ["\(s.maxBolus ?? -1),\(s.maxBasal ?? -1),\(iq ?? "")"]
        }
        let text = ([name, timeZone, "\(insulinDuration)"] + values + (more ?? [])).joined(separator: "|")
        return SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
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
        func values<Amount: Encodable>(_ amount: (Segment) -> Amount) -> [Value<Amount>] {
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
        let store = Store(
            dia: insulinDuration, timezone: timeZone, basal: values(\.basal), carbratio: values(\.carbRatio),
            sens: values(\.sensitivity), target_low: values(\.target), target_high: values(\.target))
        try c.encode([name: store], forKey: .store)
        try c.encodeIfPresent(settings, forKey: .pumpSettings)
    }
}
