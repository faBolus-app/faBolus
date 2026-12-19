import Foundation

/// An extended bolus's rules, as Tandem's Mobi app has them: part of the food's insulin now, the rest spread
/// over a duration. A correction always goes now. Offered only on a pump whose capabilities offer it
/// (`PumpCapabilities.supportsExtendedBolus`).
///
/// The durations and rates are Tandem's app's limits, not the pump's: kept as a named exception to "the app
/// adds no limit of its own", like the Mobi's 25 U maximum (owner decision).
///
/// Pure: the bolus screen asks it what to offer, and the composer asks it again before a dose is built, so
/// the two can't disagree.
public enum ExtendedBolus {
    /// What the user chose: the share of the food's insulin delivered now, and how long the rest takes.
    public struct Choice: Sendable, Hashable, Codable {
        /// Percent of the food's insulin delivered now, 0 to 90 in steps of `nowPercentStep`.
        public var nowPercent: Int
        /// How long the later part takes, seconds.
        public var duration: TimeInterval
        public init(nowPercent: Int, duration: TimeInterval) {
            self.nowPercent = nowPercent
            self.duration = duration
        }

        /// Tandem's Mobi app's first choice: half now, the rest over 2 hours.
        public static let initial = Choice(nowPercent: 50, duration: 2 * 3600)
    }

    /// A dose split for the pump.
    public struct Split: Sendable, Hashable {
        public let nowUnits: Double
        public let laterUnits: Double
        public let duration: TimeInterval
    }

    /// Why a choice can't be delivered.
    public enum Refusal: Error, Sendable, Hashable {
        /// The pump doesn't take an extended bolus, or isn't one that may be delivered to.
        case notOffered
        /// An extended bolus is already being delivered, and a second one isn't offered, as Tandem's Mobi app
        /// doesn't offer one.
        case extendedBolusRunning
        /// The food's insulin is too little to spread at a rate the pump takes.
        case tooLittleFood
        /// The now share isn't one of the offered percents for this dose and duration.
        case nowShareNotAllowed
        /// The duration is outside the range for this later part.
        case durationOutOfRange(ClosedRange<TimeInterval>?)
        /// A remote's confirmed split isn't the one the phone's fresh reads give, which this is: the remote
        /// shows it for the user to review again.
        case splitChanged(Split)
    }

    /// The shortest duration, as Tandem's Mobi app allows.
    public static let minimumDuration: TimeInterval = 15 * 60
    /// The longest duration with Control-IQ off, or with Control-IQ at its later version.
    public static let longestDuration: TimeInterval = 8 * 3600
    /// The longest duration with Control-IQ on at its first version, which Tandem's Mobi app tells from a
    /// feature bit faBolus can't name yet; so with Control-IQ on, or its state unknown, faBolus allows only
    /// this.
    public static let longestDurationWithControlIQ: TimeInterval = 2 * 3600
    /// The later part's slowest and fastest rate, units per hour.
    public static let laterRateRange: ClosedRange<Double> = 0.1...15
    /// The smallest part, now or later, units.
    public static let smallestPart = 0.05
    /// With nothing now, the least the later part may be, units: TandemKit's floor for a bolus with no
    /// standard part, from pumpX2.
    public static let smallestAllLater = 0.4
    /// The now-share step the screen offers, percent. faBolus's choice: Tandem's step isn't on record.
    public static let nowPercentStep = 10
    /// The duration step the screen offers. faBolus's choice: Tandem's step isn't on record.
    public static let durationStep: TimeInterval = 15 * 60

    private static let slack = 1e-9

    /// The longest duration for the pump's Control-IQ state: 8 hours with Control-IQ off, else 2 hours.
    /// `controlIQEnabled` `nil` (not read) takes the shorter.
    public static func longestDuration(controlIQEnabled: Bool?) -> TimeInterval {
        controlIQEnabled == false ? longestDuration : longestDurationWithControlIQ
    }

    /// Whether an extended bolus is offered for `foodUnits` of food insulin, as Tandem's Mobi app shows its
    /// switch: half the food is at least the smallest part, and that half over 2 hours is inside the later
    /// rate range.
    public static func isOffered(foodUnits: Double) -> Bool {
        guard foodUnits.isFinite, foodUnits > 0 else { return false }
        let half = foodUnits / 2
        return half >= smallestPart - slack && laterRateRange.contains(half / 2)
    }

    /// The durations allowed for a later part of `laterUnits`, as Tandem's Mobi app bounds them: no faster
    /// than 15 U/h and no slower than 0.1 U/h, inside 15 minutes and the Control-IQ longest. `nil` when no
    /// duration fits.
    public static func durationRange(laterUnits: Double, controlIQEnabled: Bool?) -> ClosedRange<TimeInterval>? {
        guard laterUnits.isFinite, laterUnits > 0 else { return nil }
        let fastest = laterUnits / laterRateRange.upperBound * 3600
        let slowest = laterUnits / laterRateRange.lowerBound * 3600
        let low = max(fastest, minimumDuration)
        let high = min(slowest, longestDuration(controlIQEnabled: controlIQEnabled))
        return low <= high + slack ? low...max(low, high) : nil
    }

    /// The durations the screen offers for `laterUnits`: the allowed range in `durationStep`s.
    public static func durationOptions(laterUnits: Double, controlIQEnabled: Bool?) -> [TimeInterval] {
        guard let range = durationRange(laterUnits: laterUnits, controlIQEnabled: controlIQEnabled) else { return [] }
        let first = (range.lowerBound / durationStep).rounded(.up) * durationStep
        return stride(from: first, through: range.upperBound + slack, by: durationStep).map { $0 }
    }

    /// The dose split for `choice`: the food's insulin less the now share goes later, rounded down to the
    /// pump's step, and the rest of the dose (the correction too) goes now. `nil` when the parts aren't
    /// ones the pump takes.
    public static func split(
        totalUnits: Double, foodUnits: Double, choice: Choice, step: Double
    ) -> Split? {
        guard totalUnits.isFinite, totalUnits > 0, foodUnits.isFinite, step > 0,
            (0..<100).contains(choice.nowPercent), choice.nowPercent % nowPercentStep == 0
        else { return nil }
        let food = min(max(0, foodUnits), totalUnits)
        let later = BolusVolume.roundedDown(food * Double(100 - choice.nowPercent) / 100, step: step)
        let now = BolusVolume.roundedDown(totalUnits - later, step: step)
        // The parts add up to the dose: one off the pump's step would lose the rest.
        guard abs(now + later - totalUnits) < 1e-6, later >= smallestPart - slack,
            now < slack || now >= smallestPart - slack,
            now >= slack || later >= smallestAllLater - slack
        else { return nil }
        return Split(nowUnits: now, laterUnits: later, duration: choice.duration)
    }

    /// The now shares the screen offers for this dose at `duration`, percent: those whose split the pump
    /// takes, with the later part inside its rate range over `duration`.
    public static func nowPercentOptions(
        totalUnits: Double, foodUnits: Double, duration: TimeInterval, step: Double, controlIQEnabled: Bool?
    ) -> [Int] {
        stride(from: 0, to: 100, by: nowPercentStep).filter {
            check(
                totalUnits: totalUnits, foodUnits: foodUnits, choice: Choice(nowPercent: $0, duration: duration),
                step: step, controlIQEnabled: controlIQEnabled) != nil
        }
    }

    /// The split for `choice`, or why it can't be delivered.
    public static func plan(
        totalUnits: Double, foodUnits: Double, choice: Choice, step: Double, controlIQEnabled: Bool?
    ) -> Result<Split, Refusal> {
        guard isOffered(foodUnits: min(foodUnits, totalUnits)) else { return .failure(.tooLittleFood) }
        guard let split = split(totalUnits: totalUnits, foodUnits: foodUnits, choice: choice, step: step) else {
            return .failure(.nowShareNotAllowed)
        }
        let range = durationRange(laterUnits: split.laterUnits, controlIQEnabled: controlIQEnabled)
        guard let range,
            range.contains(choice.duration) || abs(choice.duration - range.lowerBound) < slack
                || abs(choice.duration - range.upperBound) < slack
        else { return .failure(.durationOutOfRange(range)) }
        // The duration goes to the pump in whole seconds.
        guard choice.duration == choice.duration.rounded() else { return .failure(.durationOutOfRange(range)) }
        return .success(split)
    }

    private static func check(
        totalUnits: Double, foodUnits: Double, choice: Choice, step: Double, controlIQEnabled: Bool?
    ) -> Split? {
        try? plan(
            totalUnits: totalUnits, foodUnits: foodUnits, choice: choice, step: step,
            controlIQEnabled: controlIQEnabled
        ).get()
    }
}
