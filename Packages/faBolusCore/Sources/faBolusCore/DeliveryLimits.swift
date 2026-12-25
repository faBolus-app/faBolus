import Foundation

/// The pump's delivery limits set from the phone: its max bolus, in whole units, and its basal limit, to the thousandth
/// of a unit an hour. They are the pump's own limits, which govern every bolus and basal rate, not limits of faBolus's.
/// The ranges are what the screen offers; the pump enforces its own as well.
public enum DeliveryLimits {
    /// Whole units: 1 to 25. The top is the Mobi's own bolus ceiling.
    public static let maxBolusUnitsRange: ClosedRange<Int> = 1...25
    /// Milliunits an hour: 0.2 to 15 U/hr, in steps of 0.001.
    public static let basalLimitMilliunitsRange: ClosedRange<Int> = 200...15_000

    /// A basal limit typed in units an hour, as milliunits, or nil when it isn't one the screen takes: 0.2 to 15
    /// with up to three decimals, worked out on the digits so nothing is lost to floating point.
    public static func basalLimitMilliunits(_ text: String) -> Int? {
        guard let value = PersonalProfiles.thousandths(text, maxDecimals: 3), basalLimitMilliunitsRange.contains(value)
        else { return nil }
        return value
    }

    /// The highest basal rate of any segment of any profile, milliunits an hour; nil when no segment has one.
    /// Every profile counts, not only the active one: activating another must never put a rate over the limit. So does
    /// a rate the pump sent for a segment it marks as having none: what it does with one isn't known.
    public static func highestBasalMilliunits(in profiles: [PersonalProfile]) -> Int? {
        let set = profiles.flatMap(\.segments).compactMap(\.basalUnitsPerHour).map(PersonalProfiles.milliunits)
        return (set + profiles.compactMap(\.unmarkedBasalMilliunits)).max()
    }

    /// Why a change can't be sent.
    public enum Refusal: Sendable, Hashable {
        /// Neither limit differs from what the pump has.
        case unchanged
        case maxBolusOutOfRange
        case basalLimitOutOfRange
        /// A basal limit change needs every profile read first, to check it against their rates.
        case profilesNotRead
        /// The basal limit is below a profile's basal rate. Equal is allowed.
        case basalLimitBelowProfiles(highestMilliunits: Int)
        /// Another limits save, or a profile write with its read after, is out.
        case busy
    }

    /// Checks a change before it is sent. `profiles` is every profile on the pump, nil while they haven't all been
    /// read; only a basal limit change needs them.
    public static func check(_ change: DeliveryLimitsChange, profiles: [PersonalProfile]?) -> Refusal? {
        if change.isEmpty { return .unchanged }
        if let units = change.maxBolusUnits, !maxBolusUnitsRange.contains(units) { return .maxBolusOutOfRange }
        guard let limit = change.basalLimitMilliunits else { return nil }
        guard basalLimitMilliunitsRange.contains(limit) else { return .basalLimitOutOfRange }
        guard let profiles else { return .profilesNotRead }
        if let highest = highestBasalMilliunits(in: profiles), limit < highest {
            return .basalLimitBelowProfiles(highestMilliunits: highest)
        }
        return nil
    }
}

/// The limits a save changes, each nil when it stays as the pump has it.
public struct DeliveryLimitsChange: Sendable, Hashable {
    /// Whole units.
    public var maxBolusUnits: Int?
    /// Milliunits an hour.
    public var basalLimitMilliunits: Int?

    public init(maxBolusUnits: Int? = nil, basalLimitMilliunits: Int? = nil) {
        self.maxBolusUnits = maxBolusUnits
        self.basalLimitMilliunits = basalLimitMilliunits
    }

    /// The change from what the pump last reported (milliunits, nil while unread) to what was entered: a value
    /// equal to the pump's is left out, and one entered while the pump's is unknown counts as changed.
    public init(
        maxBolusUnits: Int?, basalLimitMilliunits: Int?, pumpMaxBolusMilliunits: Int?, pumpBasalLimitMilliunits: Int?
    ) {
        self.maxBolusUnits = maxBolusUnits.flatMap { $0 * 1000 == pumpMaxBolusMilliunits ? nil : $0 }
        self.basalLimitMilliunits = basalLimitMilliunits.flatMap { $0 == pumpBasalLimitMilliunits ? nil : $0 }
    }

    public var isEmpty: Bool { maxBolusUnits == nil && basalLimitMilliunits == nil }
}

/// How a save of the delivery limits went: each write's outcome, nil for a limit that wasn't changed. The max bolus is
/// sent only after the basal limit is taken, so it is `.notSent` when that failed.
public struct DeliveryLimitsWrite: Sendable, Hashable {
    public var basalLimit: PumpWriteOutcome?
    public var maxBolus: PumpWriteOutcome?
    /// The check that stopped the save before anything was sent, if one did.
    public var refusal: DeliveryLimits.Refusal?
    /// The pump's basal limit as the read after its write reported it, milliunits an hour; nil with no write or
    /// when that read didn't come back.
    public var reportedBasalLimitMilliunits: Int?
    /// The pump's max bolus as the read after its write reported it, milliunits; nil the same way.
    public var reportedMaxBolusMilliunits: Int?

    public init(
        basalLimit: PumpWriteOutcome? = nil, maxBolus: PumpWriteOutcome? = nil, refusal: DeliveryLimits.Refusal? = nil,
        reportedBasalLimitMilliunits: Int? = nil, reportedMaxBolusMilliunits: Int? = nil
    ) {
        self.basalLimit = basalLimit
        self.maxBolus = maxBolus
        self.refusal = refusal
        self.reportedBasalLimitMilliunits = reportedBasalLimitMilliunits
        self.reportedMaxBolusMilliunits = reportedMaxBolusMilliunits
    }

    /// Nothing reached the pump.
    public static func notSent(_ refusal: DeliveryLimits.Refusal? = nil) -> DeliveryLimitsWrite {
        DeliveryLimitsWrite(refusal: refusal)
    }
}

/// faBolus's words for the delivery limits.
public enum DeliveryLimitsCopy {
    public static let title = "Pump limits"
    public static let maxBolus = "Max bolus"
    public static let basalLimit = "Basal limit"
    public static let units = "U"
    public static let unitsPerHour = "U/hr"
    public static let save = "Save to pump"
    public static let notRead = "Not read yet"

    public static let maxBolusHelp = "The largest single bolus the pump will give: 1 to 25 units, in whole units."
    public static let basalLimitHelp =
        "The highest basal rate the pump will run while Control-IQ is off: 0.2 to 15 U/hr."
    public static func highestProfileBasal(_ milliunits: Int) -> String {
        "Your profiles' highest basal rate is \(PersonalProfiles.basalText(milliunits)) U/hr. The basal limit can't "
            + "go below it."
    }
    public static let readingProfiles = "Reading your profiles to check the basal limit against them…"

    public static func refusal(_ refusal: DeliveryLimits.Refusal) -> String? {
        switch refusal {
        case .unchanged: return nil
        case .maxBolusOutOfRange: return "Enter a max bolus of 1 to 25 whole units."
        case .basalLimitOutOfRange: return "Enter a basal limit of 0.2 to 15 U/hr, with up to three decimals."
        case .profilesNotRead:
            return "faBolus couldn't read every profile to check the basal limit against them. Nothing was sent."
        case .basalLimitBelowProfiles(let highest):
            return "A profile runs \(PersonalProfiles.basalText(highest)) U/hr, so the basal limit can't be lower. "
                + "Nothing was sent."
        case .busy:
            return "Another change to the pump's settings is still under way. Nothing was sent: try again once it's "
                + "done."
        }
    }

    /// What the pump reports after a save it took, from the reads after it.
    public static func saved(maxBolusMilliunits: Int?, basalLimitMilliunits: Int?) -> String {
        let parts = [
            maxBolusMilliunits.map { "max bolus of \(PersonalProfiles.basalText($0)) U" },
            basalLimitMilliunits.map { "basal limit of \(PersonalProfiles.basalText($0)) U/hr" }
        ].compactMap { $0 }
        guard !parts.isEmpty else { return "The pump took the new limits." }
        return "Saved. The pump reports a " + parts.joined(separator: " and a ") + "."
    }
    public static let basalSavedMaxBolusNot =
        "The pump took the basal limit but not the max bolus. What shows is what the pump has."
    public static let basalSavedMaxBolusNotSent =
        "The pump took the basal limit. The max bolus wasn't sent: a bolus began, or the pump was busy or disconnected, "
        + "before it could go. Save it again once that's over."
    public static let basalNotSaved = "The pump didn't take the basal limit, so the max bolus wasn't sent either."
    public static let notSaved = "The pump didn't take the new limit."
    public static let unconfirmed =
        "The pump didn't answer. faBolus read the limits again: what shows is what the pump has."
    /// The read after the write didn't come back either, so what the pump has isn't known.
    public static let unconfirmedNotRead =
        "The pump didn't answer, and faBolus couldn't read the limits since. What the pump has isn't known until it "
        + "does."
    public static let notSent = "Nothing was sent to the pump."
    public static let notSentBusy =
        "faBolus didn't send them: the pump is out of reach, or busy with a bolus or another change. Try again "
        + "once it's done."
}
