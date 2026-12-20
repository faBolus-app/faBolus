import Foundation

/// What each press of the pump's button adds to a quick bolus: insulin units, or grams of carbs the pump turns
/// into units by the active segment's carb ratio. The raw values are the wire's (PumpGlobals byte 5, the write's
/// byte 1), as Tandem's Mobi app numbers them.
public enum QuickBolusIncrement: Int, Sendable, Hashable, Codable, CaseIterable {
    case units = 0
    case grams = 1
}

/// The pump's quick bolus settings as it reports them (PumpGlobals): on or off, which step its button uses, and
/// both steps, the one not in use included, as the pump keeps both.
public struct QuickBolusSettings: Sendable, Hashable, Codable {
    public var enabled: Bool
    public var increment: QuickBolusIncrement
    public var unitsIncrementMilliunits: Int
    public var carbsIncrementMilligrams: Int

    public init(
        enabled: Bool, increment: QuickBolusIncrement, unitsIncrementMilliunits: Int, carbsIncrementMilligrams: Int
    ) {
        self.enabled = enabled
        self.increment = increment
        self.unitsIncrementMilliunits = unitsIncrementMilliunits
        self.carbsIncrementMilligrams = carbsIncrementMilligrams
    }
}

/// The quick bolus screen's rules, following Tandem's Mobi app's Quick Bolus screen: on or off, units or grams, and
/// a step from four fixed choices for each. A quick bolus is given from the pump's own button, so these settings are
/// on the dose path even though the write delivers nothing: they decide whether that button gives a bolus and how
/// big each press makes it.
public enum QuickBolus {
    /// The units steps Tandem's Mobi app offers, milliunits: 0.5, 1, 2 and 5 U. TandemKit builds the write with no
    /// other.
    public static let unitsChoicesMilliunits = [500, 1000, 2000, 5000]
    /// The carbs steps Tandem's Mobi app offers, milligrams: 2, 5, 10 and 15 g. TandemKit builds the write with no
    /// other.
    public static let carbsChoicesMilligrams = [2000, 5000, 10_000, 15_000]

    /// Why a change can't be sent.
    public enum Refusal: Sendable, Hashable {
        /// Nothing differs from what the pump has.
        case unchanged
        /// A step changed to one that isn't Tandem's choice. Both steps go out with every change, so both must be one.
        case stepNotOffered
        /// The pump holds a step that isn't one of Tandem's choices, and the change leaves it as it is. Both steps
        /// go out with every change and TandemKit sends none outside the choices, so nothing can be sent until that
        /// step is set to one of them; faBolus never swaps it for another behind the user's back.
        case stepHeld(QuickBolusIncrement)
        /// Grams need the active profile and the pump's clock, to find the segment running now, and one of them
        /// couldn't be read.
        case activeSegmentNotRead
        /// Grams need a carb ratio in the segment of the active profile running now, which has none.
        case carbRatioMissing
        /// Another quick bolus save, or a profile write with its read after, is out.
        case busy
    }

    /// Checks a change before it is sent. `profiles` is every profile on the pump and `pumpMinute` the minute of
    /// the pump's day, each nil while unread; only a change that leaves the button on in grams needs them, as
    /// Tandem's Mobi app checks the carb ratio only then. Where Tandem's app sends anyway because it finds no active
    /// segment, this refuses: without a carb ratio found, a press in grams has nothing to turn into insulin.
    public static func check(_ change: QuickBolusChange, profiles: [PersonalProfile]?, pumpMinute: Int?) -> Refusal? {
        if change.isEmpty { return .unchanged }
        if let held = heldStep(change) { return .stepHeld(held) }
        guard unitsChoicesMilliunits.contains(change.unitsIncrementMilliunits),
            carbsChoicesMilligrams.contains(change.carbsIncrementMilligrams)
        else { return .stepNotOffered }
        guard change.needsCarbRatio else { return nil }
        guard let profiles, let pumpMinute else { return .activeSegmentNotRead }
        guard let active = profiles.first(where: \.isActive), let segment = activeSegment(of: active, at: pumpMinute),
            segment.carbRatio != nil
        else { return .carbRatioMissing }
        return nil
    }

    /// The step the change leaves as the pump holds it though it isn't one of Tandem's choices, if one is: it can't
    /// be sent back, so the change can't be sent at all.
    public static func heldStep(_ change: QuickBolusChange) -> QuickBolusIncrement? {
        if !change.changes.contains(.unitsStep), !unitsChoicesMilliunits.contains(change.unitsIncrementMilliunits) {
            return .units
        }
        if !change.changes.contains(.carbsStep), !carbsChoicesMilligrams.contains(change.carbsIncrementMilligrams) {
            return .grams
        }
        return nil
    }

    /// The steps a picker lists: Tandem's choices, and the pump's own step beside them when it holds one outside
    /// them, so the screen shows what the pump has rather than a choice it doesn't.
    public static func choices(_ increment: QuickBolusIncrement, holding pump: QuickBolusSettings?) -> [Int] {
        let offered = increment == .units ? unitsChoicesMilliunits : carbsChoicesMilligrams
        guard let pump else { return offered }
        let held = increment == .units ? pump.unitsIncrementMilliunits : pump.carbsIncrementMilligrams
        return offered.contains(held) ? offered : (offered + [held]).sorted()
    }

    /// A step's words in a picker, marking one the pump holds outside Tandem's choices.
    public static func choiceText(_ increment: QuickBolusIncrement, _ value: Int) -> String {
        let offered = increment == .units ? unitsChoicesMilliunits : carbsChoicesMilligrams
        let text = increment == .units ? unitsText(value) : gramsText(value)
        return offered.contains(value) ? text : QuickBolusCopy.heldChoice(text)
    }

    /// The segment of `profile` running at `minute` of the pump's day: the last to start at or before it. Nil when
    /// none does, which a whole profile (one starting at midnight) never has.
    public static func activeSegment(of profile: PersonalProfile, at minute: Int) -> InsulinDeliveryProfile.Segment? {
        profile.segmentsByStart.last { $0.segment.startMinute <= minute }?.segment
    }

    /// The minute of the pump's day at a pump time (its own local seconds since 2008-01-01 00:00).
    public static func pumpMinuteOfDay(pumpTime: UInt32) -> Int { Int(pumpTime / 60) % (24 * 60) }

    /// A step as the screen writes it: "0.5 U", "2 U", "10 g".
    public static func stepText(_ increment: QuickBolusIncrement, settings: QuickBolusSettings) -> String {
        switch increment {
        case .units: return unitsText(settings.unitsIncrementMilliunits)
        case .grams: return gramsText(settings.carbsIncrementMilligrams)
        }
    }

    public static func unitsText(_ milliunits: Int) -> String {
        "\(PersonalProfiles.basalText(milliunits)) \(QuickBolusCopy.units)"
    }

    /// Milligrams in grams, with no more decimals than needed (the same shape as milliunits in units).
    public static func gramsText(_ milligrams: Int) -> String {
        "\(PersonalProfiles.basalText(milligrams)) \(QuickBolusCopy.grams)"
    }
}

/// A save of the quick bolus settings: every value sent, and which of them the pump is to apply (the change mask
/// Tandem's Mobi app builds, from the values that differ from the pump's last read).
public struct QuickBolusChange: Sendable, Hashable {
    /// The pump applies only the settings named here. The bits are the wire's: switch 1, step type 2, units step
    /// 4, carbs step 8.
    public struct Fields: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let enabled = Fields(rawValue: 1)
        public static let increment = Fields(rawValue: 2)
        public static let unitsStep = Fields(rawValue: 4)
        public static let carbsStep = Fields(rawValue: 8)
        public static let all: Fields = [.enabled, .increment, .unitsStep, .carbsStep]
    }

    public var enabled: Bool
    public var increment: QuickBolusIncrement
    public var unitsIncrementMilliunits: Int
    public var carbsIncrementMilligrams: Int
    public var changes: Fields

    public init(
        enabled: Bool, increment: QuickBolusIncrement, unitsIncrementMilliunits: Int, carbsIncrementMilligrams: Int,
        changes: Fields
    ) {
        self.enabled = enabled
        self.increment = increment
        self.unitsIncrementMilliunits = unitsIncrementMilliunits
        self.carbsIncrementMilligrams = carbsIncrementMilligrams
        self.changes = changes
    }

    /// The change from what the pump last reported (nil while unread) to what was chosen. Each field that differs
    /// is named, as Tandem's Mobi app names them, even one the switch being off leaves unused; with nothing read
    /// every field is named.
    public init(
        enabled: Bool, increment: QuickBolusIncrement, unitsIncrementMilliunits: Int, carbsIncrementMilligrams: Int,
        pump: QuickBolusSettings?
    ) {
        var changes: Fields = []
        if let pump {
            if enabled != pump.enabled { changes.insert(.enabled) }
            if increment != pump.increment { changes.insert(.increment) }
            if unitsIncrementMilliunits != pump.unitsIncrementMilliunits { changes.insert(.unitsStep) }
            if carbsIncrementMilligrams != pump.carbsIncrementMilligrams { changes.insert(.carbsStep) }
        } else {
            changes = .all
        }
        self.init(
            enabled: enabled, increment: increment, unitsIncrementMilliunits: unitsIncrementMilliunits,
            carbsIncrementMilligrams: carbsIncrementMilligrams, changes: changes)
    }

    public var isEmpty: Bool { changes.isEmpty }
    /// The button is left on in grams, which needs a carb ratio in the active segment.
    public var needsCarbRatio: Bool { enabled && increment == .grams }
}

/// How a save of the quick bolus settings went.
public struct QuickBolusWrite: Sendable, Hashable {
    /// Accepted only when the reply's status is 0 and the read after it came back whole; a status-0 reply whose
    /// read failed is unconfirmed, as Tandem's Mobi app counts it as not saved.
    public var outcome: PumpWriteOutcome
    /// The check that stopped the save before anything was sent, if one did.
    public var refusal: QuickBolus.Refusal?
    /// The settings as the read after the write reported them; nil with no write or when that read didn't come
    /// back whole.
    public var reported: QuickBolusSettings?

    public init(outcome: PumpWriteOutcome, refusal: QuickBolus.Refusal? = nil, reported: QuickBolusSettings? = nil) {
        self.outcome = outcome
        self.refusal = refusal
        self.reported = reported
    }

    /// Nothing reached the pump.
    public static func notSent(_ refusal: QuickBolus.Refusal? = nil) -> QuickBolusWrite {
        QuickBolusWrite(outcome: .notSent, refusal: refusal)
    }
}

/// faBolus's words for the quick bolus settings.
public enum QuickBolusCopy {
    public static let title = "Quick bolus"
    public static let toggle = "Quick bolus"
    public static let stepType = "Each press adds"
    public static let step = "Step"
    public static let save = "Save"
    public static let notRead = "Not read yet"
    public static let units = "U"
    public static let grams = "g"
    public static let off = "Off"
    /// A step the pump holds outside the listed ones, shown as the pump has it.
    public static func heldChoice(_ step: String) -> String { "\(step) (the pump's own)" }

    /// The settings in a few words, for the row that opens the screen: "Off", or the step a press adds.
    public static func summary(_ settings: QuickBolusSettings) -> String {
        guard settings.enabled else { return off }
        return "\(QuickBolus.stepText(settings.increment, settings: settings)) a press"
    }

    public static func typeName(_ increment: QuickBolusIncrement) -> String {
        switch increment {
        case .units: return "Insulin (units)"
        case .grams: return "Carbs (grams)"
        }
    }

    public static let offHelp =
        "With quick bolus on, a bolus can be given by pressing the pump's button, without the phone. Each press adds "
        + "one step."
    public static let unitsHelp = "Each press adds this much insulin."
    public static let gramsHelp =
        "Each press adds this many grams of carbs. The pump works out the insulin from the carb ratio of the time "
        + "segment running in your active profile."
    public static let reading = "Reading the quick bolus settings from the pump…"
    public static let readFailed = "The pump's quick bolus settings couldn't be read. Open this screen again to retry."

    public static func refusal(_ refusal: QuickBolus.Refusal) -> String? {
        switch refusal {
        case .unchanged: return nil
        case .stepNotOffered: return "Choose one of the steps listed. Nothing was sent."
        case .stepHeld(let increment):
            let kind = increment == .units ? "insulin" : "carbs"
            return "The pump holds a \(kind) step faBolus can't send back, and each save sends both steps. Nothing "
                + "was sent: set the \(kind) step to one listed first."
        case .activeSegmentNotRead:
            return "faBolus couldn't read your active profile or the pump's time to check its carb ratio. Nothing "
                + "was sent."
        case .carbRatioMissing:
            return "Carbs need a carb ratio in the time segment running now in your active profile. Add one under "
                + "Personal profiles, or use units."
        case .busy:
            return "Another change to the pump's settings is still under way. Nothing was sent: try again once it's "
                + "done."
        }
    }

    /// What the pump reports after a save it took, from the read after it.
    public static func saved(_ reported: QuickBolusSettings) -> String {
        guard reported.enabled else { return "Saved. The pump reports quick bolus off." }
        let step = QuickBolus.stepText(reported.increment, settings: reported)
        return "Saved. The pump reports quick bolus on, adding \(step) a press."
    }
    public static let notSaved = "The pump didn't save the change. What shows is what the pump has."
    public static let unconfirmed =
        "The pump didn't confirm the change, or its settings couldn't be read back. What shows is the pump's last "
        + "report; open this screen again to check."
    public static let notSent = "Nothing was sent to the pump."
    public static let changedOnPump =
        "The pump's quick bolus settings changed while you were editing. Your changes are kept; the rest now show "
        + "what the pump has."
    public static let notSentBusy =
        "faBolus didn't send it: the pump is out of reach, or busy with a bolus or another change. Try again once "
        + "it's done."
}
