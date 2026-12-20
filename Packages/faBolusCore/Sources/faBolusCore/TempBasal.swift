import Foundation

/// A temp rate set from the phone: a percent of the profile's basal for a time, on a pump with no screen of its
/// own, following Tandem's Mobi app's Temp Rate screen. The ranges and the default are the app's; the pump
/// enforces its own as well.
public enum TempBasal {
    /// The percents Tandem's Mobi app offers, in steps of 1.
    public static let percentRange: ClosedRange<Int> = 0...250
    /// The durations it offers, minutes: 15 minutes to 72 hours.
    public static let minutesRange: ClosedRange<Int> = 15...(72 * 60)
    public static let defaultPercent = 100
    public static let defaultMinutes = 15
    /// The lowest rate above zero any part of a temp rate may ask for, milliunits an hour: Tandem's Mobi app's
    /// floor, kept as an owner decision (whether the pump itself takes less isn't known).
    static let lowestDeliveredMilliunits = 100

    /// A temp rate may be started: both values in range, and not 100 %, which would change nothing (Tandem's
    /// Start stays off there).
    public static func canStart(percent: Int, minutes: Int) -> Bool {
        percentRange.contains(percent) && percent != 100 && minutesRange.contains(minutes)
    }

    /// One stretch of a profile segment the temp rate covers, by the pump's wall clock.
    public struct AffectedSegment: Sendable, Hashable {
        /// Days after today: 0 today, 1 tomorrow, and so on (a temp rate runs up to three days).
        public let day: Int
        /// Minutes after the pump's midnight that day.
        public let startMinute: Int
        public let endMinute: Int
        /// The profile's rate, units an hour; `nil` when the pump left it unset.
        public let basalUnitsPerHour: Double?
        /// The rate under the temp rate, units an hour.
        public let adjustedUnitsPerHour: Double?
    }

    /// The stretches of `segments` a temp rate of `percent` for `minutes` covers, starting at `startMinute` after
    /// the pump's midnight today. Segments repeat each day, as a profile does.
    public static func affectedSegments(
        _ segments: [InsulinDeliveryProfile.Segment], startMinute: Int, minutes: Int, percent: Int
    ) -> [AffectedSegment] {
        let sorted = segments.sorted { $0.startMinute < $1.startMinute }
        guard !sorted.isEmpty, minutes > 0 else { return [] }
        let end = startMinute + minutes
        // Each segment runs until the next one starts, the last one of a day into the next day's first, as the
        // pump runs a profile; the day before today is included for a first segment that isn't at midnight.
        var starts: [(minute: Int, segment: InsulinDeliveryProfile.Segment)] = []
        for day in -1...(end / 1440 + 1) {
            for segment in sorted { starts.append((day * 1440 + segment.startMinute, segment)) }
        }
        var result: [AffectedSegment] = []
        for (index, entry) in starts.enumerated() where index + 1 < starts.count {
            let from = max(entry.minute, startMinute)
            let until = min(starts[index + 1].minute, end)
            guard from < until else { continue }
            result.append(stretch(entry.segment, from: from, until: until, percent: percent))
        }
        return result
    }

    private static func stretch(
        _ segment: InsulinDeliveryProfile.Segment, from: Int, until: Int, percent: Int
    ) -> AffectedSegment {
        let basal = segment.basalUnitsPerHour
        let day = from / 1440
        return AffectedSegment(
            day: day, startMinute: from - day * 1440, endMinute: until - day * 1440, basalUnitsPerHour: basal,
            adjustedUnitsPerHour: basal.map { Double(adjustedMilliunits(milliunits($0), percent: percent)) / 1000 })
    }

    static func milliunits(_ units: Double) -> Int { Int((units * 1000).rounded()) }

    /// The rate a temp rate gives, milliunits an hour, rounded down as the pump can deliver no more than asked.
    static func adjustedMilliunits(_ basal: Int, percent: Int) -> Int { basal * percent / 100 }

    /// What the screen did to the percent the user picked.
    public enum Adjustment: Sendable, Hashable {
        /// Nothing: every covered stretch takes it.
        case none
        /// 0 %: no basal for the whole time, which the user is told.
        case zero
        /// Raised so no covered stretch with a basal falls below the 0.1 U/hr floor Tandem's Mobi app keeps.
        case raisedToLowest
        /// Lowered so no covered stretch goes over the pump's basal limit.
        case loweredToLimit
        /// No percent other than 100 (which changes nothing) keeps every covered stretch between the floor and
        /// the limit.
        case noPercentFits
        /// Bringing the percent into range would land on 100 %, which changes nothing, or cross it, which would
        /// turn a cut into a rise or a rise into a cut: the percent is left as asked, and the user is told which
        /// side of 100 fits. `onlyLower` when the user asked above 100, so only lower rates fit.
        case otherSideOfHundred(onlyLower: Bool)
    }

    /// The percent to offer for `percent` over the covered stretches' rates, and what was done to it. Tandem's
    /// Mobi app checks only the first stretch; faBolus checks every one, so no part of the temp rate asks the
    /// pump for a rate below the floor or above the user's basal limit.
    public static func adjust(
        percent: Int, over stretches: [AffectedSegment], basalLimitUnitsPerHour: Double?
    ) -> (percent: Int, adjustment: Adjustment) {
        if percent == 0 { return (0, .zero) }
        let basals = stretches.compactMap(\.basalUnitsPerHour).map(milliunits).filter { $0 > 0 }
        guard !basals.isEmpty else { return (percent, .none) }
        // The lowest percent at which every rate reaches the pump's lowest, and the highest at which none passes
        // the limit.
        let lowest = basals.map { (lowestDeliveredMilliunits * 100 + $0 - 1) / $0 }.max() ?? percentRange.lowerBound
        let highest =
            basalLimitUnitsPerHour.map { limit in basals.map { milliunits(limit) * 100 / $0 }.min() ?? Int.max }
            ?? Int.max
        let floor = max(lowest, percentRange.lowerBound + 1)
        let ceiling = min(highest, percentRange.upperBound)
        if floor > ceiling || (floor == 100 && ceiling == 100) { return (percent, .noPercentFits) }
        // Moved to 100 % it would change nothing, and Start stays off there; moved past it, it would go the
        // other way from what the user asked. Say which side fits instead.
        if percent < floor {
            return percent < 100 && floor >= 100
                ? (percent, .otherSideOfHundred(onlyLower: false)) : (floor, .raisedToLowest)
        }
        if percent > ceiling {
            return percent > 100 && ceiling <= 100
                ? (percent, .otherSideOfHundred(onlyLower: true)) : (ceiling, .loweredToLimit)
        }
        return (percent, .none)
    }
}

/// Why the pump said no to a temp rate, from its reply's result (byte 3 of SetTempRate's reply, as Tandem's Mobi
/// app names it).
public enum TempBasalRefusal: Int, Sendable, Hashable {
    case invalidValues = 1
    case pumpCannotStartNow = 2
    case alreadyRunning = 3
}

/// How a temp rate start went: the write's outcome, and the pump's reason when it gave one.
public struct TempBasalStart: Sendable, Hashable {
    public let outcome: PumpWriteOutcome
    public let refusal: TempBasalRefusal?

    public init(outcome: PumpWriteOutcome, refusal: TempBasalRefusal? = nil) {
        self.outcome = outcome
        self.refusal = refusal
    }
}

/// faBolus's words for a temp rate.
public enum TempBasalCopy {
    public static let title = "Temporary basal"
    public static let percent = "Rate"
    public static let duration = "Duration"
    public static let affected = "Basal over this time"
    public static let start = "Start"
    public static let stop = "End temporary basal"
    public static let running = "On"
    public static let off = "Off"
    /// Shown marked when the temp rate isn't known from a recent read.
    public static func old(_ percent: Int?) -> String { percent.map { "\($0)% (old)" } ?? "Not known" }
    /// The pump reports a temp rate running whose percent hasn't been read lately.
    public static func onRateNotRead(_ percent: Int?) -> String {
        percent.map { "\(running), \($0)% (old)" } ?? "\(running), rate not read"
    }
    public static let rateNotRead =
        "The pump reports a temporary basal running, but faBolus hasn't read its rate yet. You can still end it."

    public static let zero = "At 0% the pump gives no basal insulin until the temporary basal ends."
    public static func raised(to percent: Int) -> String {
        "faBolus keeps every part of a temporary basal at Tandem's Mobi app's floor of 0.1 U/hr or more, and "
            + "that rate would go under it for part of this time. Set to \(percent)%."
    }
    public static func lowered(to percent: Int, limitUnitsPerHour: Double) -> String {
        "That rate would go over your basal limit of \(formatUnits(limitUnitsPerHour))/hr for part of "
            + "this time. Set to \(percent)%."
    }
    public static let noPercentFits =
        "No rate keeps every part of this time between Tandem's Mobi app's floor of 0.1 U/hr and your basal "
        + "limit. Try a shorter time."
    public static func otherSideOfHundred(onlyLower: Bool) -> String {
        onlyLower
            ? "Any rate over 100% would go over your basal limit for part of this time. Pick a lower rate."
            : "Any rate under 100% would go under Tandem's Mobi app's floor of 0.1 U/hr for part of this time. "
                + "Pick a higher rate."
    }
    public static let notSentBusy =
        "faBolus didn't send it: the pump is busy with a bolus or another change. Try again once it's done."
    public static let limitNotRead = "faBolus is reading your basal limit from the pump. Start opens once it has."
    public static let needsProfile = "The pump's active profile hasn't been read yet."
    public static let malfunction = "No temporary basal while the pump reports a malfunction."
    public static let resumeFirst = "Resume insulin to set a temporary basal."
    public static let closed = "This can't be changed right now."
    public static let waitingForPump = "Waiting for the pump to report the last change."
    public static let bolusGoing = "Not while a bolus is being delivered."
    public static let notKnown = "faBolus is reading the temporary basal from the pump."

    public static func started(percent: Int, minutes: Int) -> String {
        "Temporary basal of \(percent)% started for \(formatDuration(TimeInterval(minutes * 60)))."
    }
    public static func notStarted(_ refusal: TempBasalRefusal?) -> String {
        switch refusal {
        case .invalidValues: return "The pump didn't take that rate or duration."
        case .pumpCannotStartNow: return "The pump can't start a temporary basal right now."
        case .alreadyRunning: return "A temporary basal is already running."
        case nil: return "The temporary basal didn't start."
        }
    }
    public static let unconfirmed = "The pump didn't answer. faBolus is reading it again to see what it's doing."

    public static let stopQuestion = "End the temporary basal?"
    public static func stopDetail(percent: Int, timeLeft: String?) -> String {
        timeLeft.map { "\(percent)% now, \($0)." } ?? "\(percent)% now."
    }
    public static let stopDetailRateNotRead = "faBolus hasn't read this temporary basal's rate yet."
    public static let stopped = "Temporary basal ended."
    public static let notStopped = "The temporary basal didn't end."
    public static let ended = "The temporary basal has ended."
}
