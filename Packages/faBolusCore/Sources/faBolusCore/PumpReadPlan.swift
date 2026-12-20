import Foundation

/// How the app reads a pump and what it takes each reply to mean, as one value of the pump's capabilities:
/// t:connect's plan for a pump with its own screen, Tandem's Mobi app's for one without. The session builds
/// its reads from this, never from the model.
public struct PumpReadPlan: Sendable, Hashable {
    /// Whose per-notice read table the session follows.
    public enum Notices: Sendable, Hashable {
        /// t:connect's, for a t:slim.
        case tconnect
        /// Tandem's Mobi app's: the home-screen mirror only on its own bit, and reads for the malfunction (3),
        /// global settings (24), snooze (25) and pumping-status (26) bits t:connect ignores.
        case mobi
    }

    /// Where the suspended and temp-rate states come from.
    public enum BasalSource: Sendable, Hashable {
        /// The home-screen mirror's basal icon, with TempRate for a temp rate's percent, as t:connect.
        case homeScreenMirror
        /// CurrentBasalStatus's modified bits (0 suspended, 1 temp rate), with TempRateStatus for a temp
        /// rate's percent and time left, as Tandem's Mobi app.
        case basalStatusFlags
    }

    /// What says whether the pump's own CGM reading may fill a correction.
    public enum CorrectionCheck: Sendable, Hashable {
        /// The home-screen mirror's CGM state (sensor state, check BG) read for the dose, then the
        /// calculator's auto-fill flag, as faBolus checks a t:slim.
        case homeScreenMirror
        /// The calculator snapshot read for the dose: its reading (there only when the snapshot marks it
        /// valid) and the pump's auto-fill flag, as Tandem's Mobi app's calculator checks it.
        case calculatorSnapshot
    }

    /// Where "low" and "empty" for the cartridge come from.
    public enum CartridgeLowSource: Sendable, Hashable {
        /// The level is below the pump's low-insulin threshold, as t:connect marks it.
        case threshold
        /// The cartridge gauge's own fill status (normal, plus, low, empty), as Tandem's Mobi app reads it.
        case gauge
    }

    /// How long a bolus takes on this pump, for knowing when one should have ended: the time it is pending
    /// before it delivers, and its rate, which on a Mobi is faster from a size up.
    public struct BolusTiming: Sendable, Hashable {
        public var pendingSeconds: TimeInterval
        public var secondsPerUnit: TimeInterval
        /// The faster rate, and the size from which it applies, if the pump has one.
        public var largeSecondsPerUnit: TimeInterval?
        public var largeFromUnits: Double?

        public init(
            pendingSeconds: TimeInterval, secondsPerUnit: TimeInterval, largeSecondsPerUnit: TimeInterval? = nil,
            largeFromUnits: Double? = nil
        ) {
            self.pendingSeconds = pendingSeconds
            self.secondsPerUnit = secondsPerUnit
            self.largeSecondsPerUnit = largeSecondsPerUnit
            self.largeFromUnits = largeFromUnits
        }

        /// How long delivering `units` takes once the pending phase is over.
        public func deliverySeconds(units: Double) -> TimeInterval {
            if let large = largeSecondsPerUnit, let from = largeFromUnits, units >= from { return units * large }
            return units * secondsPerUnit
        }
    }

    public var notices: Notices
    /// The home-screen mirror is read: the CGM's state, the trend icon and the status icons. Tandem's Mobi app
    /// reads it too, on connecting, on refreshing and on its home-screen bit.
    public var readsHomeScreenMirror: Bool
    public var basal: BasalSource
    public var correctionCheck: CorrectionCheck
    public var cartridgeLow: CartridgeLowSource
    /// The last bolus (form C) is read with the routine status reads, for the dashboard's "Last bolus": a
    /// pump without a screen shows it nowhere else.
    public var readsLastBolusWithStatus: Bool
    /// The secondary feature set is read once a connection, for the CGM status form.
    public var readsSecondaryFeatures: Bool
    /// The pump reports a malfunction beside each active alarm, alert and reminder, with the same id; those
    /// twins aren't malfunctions and are left out.
    public var filtersMalfunctionTwins: Bool
    /// The malfunction's code is read (HighestAAM) when one shows, for the code Tandem's support asks for.
    public var readsMalfunctionCode: Bool
    /// The pump never replays a notice raised while the link was down, so the bolus status is read again
    /// this long after a bolus's expected end; `nil` when the timed reads are the only backstop.
    public var bolusRereadAfterExpectedEnd: TimeInterval?
    /// How long a bolus takes, when it's known for the model.
    public var bolusTiming: BolusTiming?
    /// The pump's own clock is kept for display: a pump with no screen shows its time nowhere else.
    public var recordsPumpClock: Bool

    public init(
        notices: Notices, readsHomeScreenMirror: Bool, basal: BasalSource, correctionCheck: CorrectionCheck,
        cartridgeLow: CartridgeLowSource, readsLastBolusWithStatus: Bool, readsSecondaryFeatures: Bool,
        filtersMalfunctionTwins: Bool,
        readsMalfunctionCode: Bool, bolusRereadAfterExpectedEnd: TimeInterval?, bolusTiming: BolusTiming?,
        recordsPumpClock: Bool
    ) {
        self.notices = notices
        self.readsHomeScreenMirror = readsHomeScreenMirror
        self.basal = basal
        self.correctionCheck = correctionCheck
        self.cartridgeLow = cartridgeLow
        self.readsLastBolusWithStatus = readsLastBolusWithStatus
        self.readsSecondaryFeatures = readsSecondaryFeatures
        self.filtersMalfunctionTwins = filtersMalfunctionTwins
        self.readsMalfunctionCode = readsMalfunctionCode
        self.bolusRereadAfterExpectedEnd = bolusRereadAfterExpectedEnd
        self.bolusTiming = bolusTiming
        self.recordsPumpClock = recordsPumpClock
    }

    /// t:connect's plan, which the t:slim keeps unchanged.
    public static let tconnect = PumpReadPlan(
        notices: .tconnect, readsHomeScreenMirror: true, basal: .homeScreenMirror, correctionCheck: .homeScreenMirror,
        cartridgeLow: .threshold,
        readsLastBolusWithStatus: false, readsSecondaryFeatures: false, filtersMalfunctionTwins: false,
        readsMalfunctionCode: false, bolusRereadAfterExpectedEnd: nil, bolusTiming: nil, recordsPumpClock: false)

    /// Tandem's Mobi app's plan. The bolus timing is what a Mobi's own logs show: `requesting` for 15 s in
    /// every bolus, then 28.75 s a unit below 10 U and 11.2 s a unit from 10 U.
    public static let mobi = PumpReadPlan(
        notices: .mobi, readsHomeScreenMirror: true, basal: .basalStatusFlags, correctionCheck: .calculatorSnapshot,
        cartridgeLow: .gauge,
        readsLastBolusWithStatus: true, readsSecondaryFeatures: true, filtersMalfunctionTwins: true,
        readsMalfunctionCode: true, bolusRereadAfterExpectedEnd: 30,
        bolusTiming: BolusTiming(
            pendingSeconds: 15, secondsPerUnit: 28.745858684009523, largeSecondsPerUnit: 11.200233479381131,
            largeFromUnits: 10), recordsPumpClock: true)
}
