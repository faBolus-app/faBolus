import Foundation

/// The pump's active insulin delivery profile, read whole (ProfileStatus, IDPSettings, then every
/// IDPSegment), as t:connect and Mobi read it. Informational: the pump's own calculator still governs every
/// dose, and nothing here reaches the dose path. It feeds models that need each moment's setting, such as
/// the missed-meal detector, where the calculator snapshot gives only the current segment's.
public struct InsulinDeliveryProfile: Sendable, Hashable, Codable {
    /// One time segment. Each value is nil when the pump marks that field unset (the segment's status bits),
    /// so an unset field is never read as zero.
    public struct Segment: Sendable, Hashable, Codable {
        /// Minutes after the pump's midnight, by the pump's own wall clock.
        public var startMinute: Int
        public var basalUnitsPerHour: Double?
        /// Grams per unit.
        public var carbRatio: Double?
        public var targetMgdl: Int?
        /// mg/dL per unit (the correction factor).
        public var insulinSensitivity: Int?

        public init(
            startMinute: Int, basalUnitsPerHour: Double?, carbRatio: Double?, targetMgdl: Int?,
            insulinSensitivity: Int?
        ) {
            self.startMinute = startMinute
            self.basalUnitsPerHour = basalUnitsPerHour
            self.carbRatio = carbRatio
            self.targetMgdl = targetMgdl
            self.insulinSensitivity = insulinSensitivity
        }
    }

    /// The pump's ID for this profile (not its slot). 0 is a valid ID.
    public var profileID: Int
    public var name: String
    /// Minutes, as IDPSettings reports it. Tandem's apps show 5 h whenever Control-IQ is on; whether this
    /// field reports the stored value then is unverified (docs/UNVERIFIED-GUESSES.md).
    public var insulinDurationMinutes: Int
    public var carbEntryEnabled: Bool
    /// Sorted by start, the first starting at minute 0.
    public var segments: [Segment]
    /// The pump's wall clock minus the phone's, seconds, both counted from 2008-01-01 00:00 (the pump's
    /// epoch, local to whatever its clock is set to). Places a phone time on the pump's day, so a segment
    /// boundary is found by the pump's clock, which may be in another time zone or an hour off after a DST
    /// change nobody made on the pump.
    public var wallClockOffset: TimeInterval

    public init(
        profileID: Int, name: String, insulinDurationMinutes: Int, carbEntryEnabled: Bool, segments: [Segment],
        wallClockOffset: TimeInterval
    ) {
        self.profileID = profileID
        self.name = name
        self.insulinDurationMinutes = insulinDurationMinutes
        self.carbEntryEnabled = carbEntryEnabled
        self.segments = segments.sorted { $0.startMinute < $1.startMinute }
        self.wallClockOffset = wallClockOffset
    }

    /// 2008-01-01 00:00 UTC, the zero the pump's clock counts from.
    public static let pumpEpoch = Date(timeIntervalSince1970: 1_199_145_600)
    static let minutesPerDay = 24 * 60

    /// The minute of the pump's day at a phone time.
    public func pumpMinuteOfDay(at date: Date) -> Int {
        let seconds = (date.timeIntervalSince(Self.pumpEpoch) + wallClockOffset).rounded(.down)
        let minute = Int(seconds / 60) % Self.minutesPerDay
        return minute < 0 ? minute + Self.minutesPerDay : minute
    }

    /// The segment in effect at a phone time. Nil when the profile has no segment starting at the pump's
    /// midnight, which a whole profile always has.
    public func segment(at date: Date) -> Segment? {
        let minute = pumpMinuteOfDay(at: date)
        guard segments.first?.startMinute == 0 else { return nil }
        return segments.last { $0.startMinute <= minute }
    }

    /// Each segment boundary between `start` and `end`, with the segment that begins there; the first entry
    /// is the segment in effect at `start`. The timeline a model integrates over.
    public func timeline(from start: Date, to end: Date) -> [(start: Date, segment: Segment)] {
        guard start < end, let first = segment(at: start) else { return [] }
        var result: [(start: Date, segment: Segment)] = [(start, first)]
        // The pump's midnight before `start`, in phone time, then each segment's start on each pump day.
        let startMinute = pumpMinuteOfDay(at: start)
        let secondsIntoMinute = (start.timeIntervalSince(Self.pumpEpoch) + wallClockOffset)
            .truncatingRemainder(dividingBy: 60)
        let dayStart = start.addingTimeInterval(-Double(startMinute) * 60 - secondsIntoMinute)
        var day = 0
        while true {
            for segment in segments {
                let at = dayStart.addingTimeInterval(Double(day * Self.minutesPerDay + segment.startMinute) * 60)
                if at <= start { continue }
                if at >= end { return result }
                result.append((at, segment))
            }
            day += 1
        }
    }
}
