import Foundation

/// Control-IQ's own settings as the pump reports them (ControlIQInfo): on or off, the user's weight and their total
/// daily insulin, which Control-IQ needs before it can run.
public struct ControlIQSettings: Sendable, Hashable, Codable {
    public var enabled: Bool
    /// The weight as the pump holds it, in `weightUnitRaw`; 0 is the pump's "not set".
    public var weight: Int
    /// 1 pounds, 2 kilograms, 0 not set, as Tandem's Mobi app numbers them.
    public var weightUnitRaw: Int
    /// Whole units; 0 is the pump's "not set".
    public var totalDailyInsulin: Int

    public init(enabled: Bool, weight: Int, weightUnitRaw: Int, totalDailyInsulin: Int) {
        self.enabled = enabled
        self.weight = weight
        self.weightUnitRaw = weightUnitRaw
        self.totalDailyInsulin = totalDailyInsulin
    }

    /// The weight in whole pounds, nil when the pump has none. Tandem's Mobi app reads the number as pounds
    /// whatever unit byte comes with it, as it only ever sends pounds; a weight the pump marks as kilograms is
    /// converted here instead, so it isn't shown as less than half of itself.
    public var weightPounds: Int? {
        guard weight > 0 else { return nil }
        guard weightUnitRaw == 2 else { return weight }
        return Int((Double(weight) * ControlIQ.poundsPerKilogram).rounded())
    }

    /// The total daily insulin in whole units, nil when the pump has none.
    public var totalDailyInsulinUnits: Int? { totalDailyInsulin > 0 ? totalDailyInsulin : nil }
}

/// Control-IQ's settings set from the phone, following Tandem's Mobi app's Control-IQ screen: the switch, the weight
/// in whole pounds and the total daily insulin in whole units. Turning it on needs a complete active profile, which
/// the app checks before anything is sent; the pump checks for itself as well, and says why when it refuses.
public enum ControlIQ {
    /// Whole pounds, as Tandem's Mobi app offers them. Sent as pounds always: kilograms are only shown beside.
    public static let weightPoundsRange: ClosedRange<Int> = 20...440
    /// Whole units.
    public static let totalDailyInsulinRange: ClosedRange<Int> = 5...200
    static let poundsPerKilogram = 2.204_622_621_8

    /// A weight in pounds in kilograms, to one decimal, for showing beside it.
    public static func kilogramsText(pounds: Int) -> String {
        String(format: "%.1f", Double(pounds) / poundsPerKilogram)
    }

    /// A whole number typed into a field, or nil when it isn't one: digits only, no sign or fraction.
    public static func wholeNumber(_ text: String) -> Int? {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, typed.count <= 4, typed.allSatisfy(\.isASCII), typed.allSatisfy(\.isNumber) else {
            return nil
        }
        return Int(typed)
    }

    /// Why a change can't be sent.
    public enum Refusal: Sendable, Hashable {
        /// Nothing differs from what the pump has.
        case unchanged
        case weightOutOfRange
        case totalDailyInsulinOutOfRange
        /// Turning on needs every profile read first, to check the active one.
        case profilesNotRead
        /// Turning on needs an active profile with carbs on and every field of every segment set.
        case activeProfileIncomplete
        /// Another Control-IQ save, or a profile write with its read after, is out.
        case busy
        /// A value the save doesn't name, going back as the pump reported it, is neither 0 nor in range, so
        /// TandemKit won't send it.
        case pumpValueOutOfRange
    }

    /// Checks a change before it is sent, as Tandem's Mobi app checks it. `profiles` is every profile on the pump,
    /// nil while they haven't all been read; only turning Control-IQ on needs them. Both values go out with every
    /// change, but the pump applies only those the mask names, so only those must be in range: the others go as
    /// the pump last reported them, 0 when it holds none. A save that leaves Control-IQ on, turning it on included,
    /// needs both in range whatever the mask names, as Control-IQ works from them and as Tandem's Mobi app keeps
    /// Save off while either is unset. Only turning it off may send an unset value back as 0. An unnamed value that
    /// is neither 0 nor in range is refused, as TandemKit refuses it, rather than replaced with one the pump didn't
    /// report.
    public static func check(_ change: ControlIQSettingsChange, profiles: [PersonalProfile]?) -> Refusal? {
        if change.isEmpty { return .unchanged }
        if change.enabled || change.changes.contains(.weight), !weightPoundsRange.contains(change.weightPounds) {
            return .weightOutOfRange
        }
        if change.enabled || change.changes.contains(.totalDailyInsulin),
            !totalDailyInsulinRange.contains(change.totalDailyInsulinUnits)
        {
            return .totalDailyInsulinOutOfRange
        }
        func sendable(_ value: Int, _ range: ClosedRange<Int>) -> Bool { value == 0 || range.contains(value) }
        guard sendable(change.weightPounds, weightPoundsRange),
            sendable(change.totalDailyInsulinUnits, totalDailyInsulinRange)
        else { return .pumpValueOutOfRange }
        guard change.turnsOn else { return nil }
        guard let profiles else { return .profilesNotRead }
        guard profiles.first(where: \.isActive)?.isComplete == true else { return .activeProfileIncomplete }
        return nil
    }
}

/// A save of Control-IQ's settings: every value sent, and which of them the pump is to apply (the change mask
/// Tandem's Mobi app builds, from the values that differ from the pump's last read).
public struct ControlIQSettingsChange: Sendable, Hashable {
    /// The pump applies only the settings named here. The bits are the wire's: switch 1, weight 2, total 4.
    public struct Fields: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let enabled = Fields(rawValue: 1)
        public static let weight = Fields(rawValue: 2)
        public static let totalDailyInsulin = Fields(rawValue: 4)
        public static let all: Fields = [.enabled, .weight, .totalDailyInsulin]
    }

    public var enabled: Bool
    public var weightPounds: Int
    public var totalDailyInsulinUnits: Int
    public var changes: Fields

    public init(enabled: Bool, weightPounds: Int, totalDailyInsulinUnits: Int, changes: Fields) {
        self.enabled = enabled
        self.weightPounds = weightPounds
        self.totalDailyInsulinUnits = totalDailyInsulinUnits
        self.changes = changes
    }

    /// The change from what the pump last reported (nil while unread) to what was entered. With nothing read every
    /// setting is named, as Tandem's Mobi app names them then. A value the pump doesn't hold reads as 0, as it
    /// reports it.
    public init(enabled: Bool, weightPounds: Int, totalDailyInsulinUnits: Int, pump: ControlIQSettings?) {
        var changes: Fields = []
        if let pump {
            if enabled != pump.enabled { changes.insert(.enabled) }
            if weightPounds != (pump.weightPounds ?? 0) { changes.insert(.weight) }
            if totalDailyInsulinUnits != (pump.totalDailyInsulinUnits ?? 0) { changes.insert(.totalDailyInsulin) }
        } else {
            changes = .all
        }
        self.init(
            enabled: enabled, weightPounds: weightPounds, totalDailyInsulinUnits: totalDailyInsulinUnits,
            changes: changes)
    }

    /// Turning off a Control-IQ the pump reports: only the switch is named, and the weight and total go as the pump
    /// holds them, 0 for one it doesn't, so a pump with neither set can still have Control-IQ turned off.
    public init(turningOff pump: ControlIQSettings) {
        self.init(
            enabled: false, weightPounds: pump.weightPounds ?? 0,
            totalDailyInsulinUnits: pump.totalDailyInsulinUnits ?? 0, changes: pump.enabled ? .enabled : [])
    }

    public var isEmpty: Bool { changes.isEmpty }
    /// The save turns Control-IQ on, rather than leaving it on or turning it off.
    public var turnsOn: Bool { enabled && changes.contains(.enabled) }
}

/// The reasons the pump gives in its reply (bytes 1 and 2) for not taking Control-IQ's settings, as Tandem's Mobi
/// app names the bits; Tandem's app never shows them. The bits are the wire's.
public struct ControlIQPumpRefusal: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public static let basalRateMissing = ControlIQPumpRefusal(rawValue: 1 << 0)
    public static let carbRatioMissing = ControlIQPumpRefusal(rawValue: 1 << 1)
    public static let targetMissing = ControlIQPumpRefusal(rawValue: 1 << 2)
    public static let correctionFactorMissing = ControlIQPumpRefusal(rawValue: 1 << 3)
    public static let bolusEntryType = ControlIQPumpRefusal(rawValue: 1 << 4)
    public static let weightMissing = ControlIQPumpRefusal(rawValue: 1 << 5)
    public static let totalDailyInsulinMissing = ControlIQPumpRefusal(rawValue: 1 << 6)
    public static let tempRateActive = ControlIQPumpRefusal(rawValue: 1 << 7)
    public static let extendedBolusActive = ControlIQPumpRefusal(rawValue: 1 << 8)
    static let named: ControlIQPumpRefusal = ControlIQPumpRefusal(rawValue: 0x1FF)
}

/// How a save of Control-IQ's settings went.
public struct ControlIQSettingsWrite: Sendable, Hashable {
    public var outcome: PumpWriteOutcome
    /// The check that stopped the save before anything was sent, if one did.
    public var refusal: ControlIQ.Refusal?
    /// The reasons a refusing reply gave (status not 0); empty for a reply with status 0, whose bits aren't read.
    public var pumpRefusal: ControlIQPumpRefusal
    /// The settings as the read after the write reported them; nil with no write or when that read didn't come
    /// back whole.
    public var reported: ControlIQSettings?

    public init(
        outcome: PumpWriteOutcome, refusal: ControlIQ.Refusal? = nil, pumpRefusal: ControlIQPumpRefusal = [],
        reported: ControlIQSettings? = nil
    ) {
        self.outcome = outcome
        self.refusal = refusal
        self.pumpRefusal = pumpRefusal
        self.reported = reported
    }

    /// Nothing reached the pump.
    public static func notSent(_ refusal: ControlIQ.Refusal? = nil) -> ControlIQSettingsWrite {
        ControlIQSettingsWrite(outcome: .notSent, refusal: refusal)
    }
}

/// faBolus's words for Control-IQ's settings.
public enum ControlIQSettingsCopy {
    public static let title = "Control-IQ settings"
    public static let toggle = "Control-IQ"
    public static let weight = "Weight"
    public static let pounds = "lb"
    public static let totalDailyInsulin = "Total daily insulin"
    public static let units = "U"
    public static let save = "Save"
    public static let notSet = "Not set"
    public static let notRead = "Not read yet"
    public static let on = "On"
    public static let off = "Off"

    public static func kilograms(pounds: Int) -> String { "about \(ControlIQ.kilogramsText(pounds: pounds)) kg" }

    public static let valuesHelp =
        "Control-IQ works from these two values. Weight is 20 to 440 lb and total daily insulin 5 to 200 U, both in "
        + "whole numbers. The pump takes weight in pounds; kilograms are shown only as a guide."
    public static let offHelp = "Control-IQ is off. Turn it on to set your weight and total daily insulin."
    public static let readingProfiles = "Reading your profiles to check the active one…"

    public static let turnOffTitle = "Switch Control-IQ off?"
    public static let turnOffMessage =
        "When you save, Control-IQ stops adjusting your insulin. Sleep or Exercise, if one is on, ends as well, and "
        + "the pump delivers your active profile's basal rates."
    public static let turnOff = "Switch off"
    public static let keepOn = "Keep it on"

    public static func refusal(_ refusal: ControlIQ.Refusal) -> String? {
        switch refusal {
        case .unchanged: return nil
        case .weightOutOfRange: return "Enter a weight of 20 to 440 lb, in whole pounds."
        case .totalDailyInsulinOutOfRange: return "Enter a total daily insulin of 5 to 200 U, in whole units."
        case .profilesNotRead:
            return "faBolus couldn't read your profiles to check the active one. Nothing was sent."
        case .activeProfileIncomplete:
            return "Control-IQ can't go on yet: your active profile needs carbs on, and each of its time segments "
                + "needs its basal rate, carb ratio, correction factor and target. Finish it under Personal profiles."
        case .busy:
            return "Another change to the pump's settings is still under way. Nothing was sent: try again once it's "
                + "done."
        case .pumpValueOutOfRange:
            return "The pump reports a weight or total daily insulin outside what faBolus can send back (20 to 440 "
                + "lb, 5 to 200 U). Nothing was sent."
        }
    }

    /// Each reason the pump gave, in a sentence.
    public static func pumpRefused(_ reasons: ControlIQPumpRefusal) -> String {
        var parts: [String] = []
        if reasons.contains(.basalRateMissing) {
            parts.append("a time segment of the active profile has no basal rate")
        }
        if reasons.contains(.carbRatioMissing) { parts.append("a time segment has no carb ratio") }
        if reasons.contains(.targetMissing) { parts.append("a time segment has no target") }
        if reasons.contains(.correctionFactorMissing) { parts.append("a time segment has no correction factor") }
        if reasons.contains(.bolusEntryType) {
            parts.append("the active profile's bolus entry setting doesn't suit it")
        }
        if reasons.contains(.weightMissing) { parts.append("no weight is set") }
        if reasons.contains(.totalDailyInsulinMissing) { parts.append("no total daily insulin is set") }
        if reasons.contains(.tempRateActive) { parts.append("a temp rate is running") }
        if reasons.contains(.extendedBolusActive) { parts.append("an extended bolus is running") }
        let unknown = reasons.subtracting(.named)
        if !unknown.isEmpty { parts.append("of a reason faBolus doesn't know (code \(unknown.rawValue))") }
        guard !parts.isEmpty else { return notSaved }
        return "The pump didn't save it because " + parts.joined(separator: "; ") + "."
    }

    /// What the pump reports after a save it took, from the read after it.
    public static func saved(_ reported: ControlIQSettings?) -> String {
        guard let reported else { return savedNotRead }
        guard reported.enabled else { return "Saved. The pump reports Control-IQ off." }
        let weight = reported.weightPounds.map { "\($0) lb" } ?? "no weight"
        let total = reported.totalDailyInsulinUnits.map { "\($0) U a day" } ?? "no total daily insulin"
        return "Saved. The pump reports Control-IQ on, with \(weight) and \(total)."
    }
    public static let savedNotRead = "The pump took the change. Its settings couldn't be read back yet."
    public static let notSaved = "The pump didn't save the change. What shows is what the pump has."
    public static let unconfirmed =
        "The pump didn't answer. faBolus read Control-IQ again: what shows is what the pump has."
    public static let notSent = "Nothing was sent to the pump."
    public static let notSentBusy =
        "faBolus didn't send it: the pump is out of reach, or busy with a bolus or another change. Try again once "
        + "it's done."
}
