import Foundation

/// The pump's own alerts and reminders, set from the phone on a pump with no screen of its own, following Tandem's
/// Mobi app's Alerts & Sounds screens: the low-insulin alert and Auto-Off, the glucose reminders, the meal-bolus
/// reminders and the site change reminder. The ranges and defaults are the app's; the pump enforces its own as
/// well. None of these changes delivery, apart from Auto-Off stopping it after a long time with no interaction.
public enum PumpAlertRules {
    /// The low-insulin alert's levels Tandem's Mobi app takes, whole units.
    public static let lowInsulinRange: ClosedRange<Int> = 15...40
    /// Auto-Off's times, hours, in steps of 1. pumpX2 calls the field minutes; Tandem's Mobi app writes and reads
    /// hours, and TandemKit builds it only from 5 to 24 hours.
    public static let autoOffHoursRange: ClosedRange<Int> = 5...24
    /// The meal-bolus reminders' windows, minutes: 5 minutes to 4 hours.
    public static let mealWindowMinutesRange: ClosedRange<Int> = 5...240
    /// A new meal-bolus reminder's window, as Tandem's Mobi app fills an empty one: 12:00 for 2 hours.
    public static let defaultMealStartMinute = 12 * 60
    public static let defaultMealWindowMinutes = 120
    /// The pump keeps four meal-bolus reminders.
    public static let mealReminderCount = 4
    /// The site change reminder's days ahead.
    public static let siteChangeDaysRange: ClosedRange<Int> = 1...3
    /// Every day of the week, Monday bit 0 to Sunday bit 6, as the pump keeps the days.
    public static let everyDay = 0x7F

    /// Auto-Off's mask: Tandem's Mobi app always marks both fields changed.
    static let autoOffChanges = 0x03
    /// The site change reminder's mask: Tandem's Mobi app always marks all three fields changed.
    static let siteChangeChanges = 0x07
}

/// One of the pump's glucose reminders. The raw values are the reminder type Tandem's Mobi app sends (byte 0 of
/// SetBGReminder).
public enum PumpGlucoseReminderKind: Int, Sendable, Hashable, CaseIterable {
    case high = 0
    case low = 1
    case afterBolus = 2

    /// The glucose the reminder checks against, mg/dL; `nil` for the after-bolus reminder, which has none.
    public var thresholdRange: ClosedRange<Int>? {
        switch self {
        case .low: return 70...120
        case .high: return 150...300
        case .afterBolus: return nil
        }
    }

    /// The minutes it waits, as Tandem's Mobi app offers them.
    public var minutesRange: ClosedRange<Int> {
        switch self {
        case .low: return 10...20
        case .high, .afterBolus: return 60...180
        }
    }
}

/// The pump's reminders as it last reported them (its Reminders reply, op 89): nine reminders, then the glucose
/// levels and the site change's days.
public struct PumpReminders: Sendable, Hashable, Codable {
    /// One reminder's fields, as the pump keeps them.
    public struct Reminder: Sendable, Hashable, Codable {
        public var enabled: Bool
        /// The reminder's u32 field Tandem's Mobi app calls its frequency: minutes for the glucose reminders, and
        /// the minute of the day for the site change.
        public var frequency: Int
        /// Minutes after midnight, for the meal-bolus reminders.
        public var startMinute: Int
        public var endMinute: Int
        /// The days it runs, Monday bit 0 to Sunday bit 6.
        public var days: Int

        public init(enabled: Bool, frequency: Int, startMinute: Int, endMinute: Int, days: Int) {
            self.enabled = enabled
            self.frequency = frequency
            self.startMinute = startMinute
            self.endMinute = endMinute
            self.days = days
        }

        /// A meal-bolus reminder's start and length, minutes; `nil` for one never set (Tandem's Mobi app then
        /// offers 12:00 for 2 hours). A window past midnight ends the next day.
        public var mealWindow: (startMinute: Int, minutes: Int)? {
            guard (0..<1440).contains(startMinute), (0..<1440).contains(endMinute) else { return nil }
            let minutes = (endMinute - startMinute + 1440) % 1440
            guard PumpAlertRules.mealWindowMinutesRange.contains(minutes) else { return nil }
            return (startMinute, minutes)
        }
    }

    public var lowGlucose: Reminder
    public var highGlucose: Reminder
    public var siteChange: Reminder
    /// The four meal-bolus reminders, in the pump's order (its index 0 to 3).
    public var mealBolus: [Reminder]
    public var afterBolus: Reminder
    /// The low and high glucose reminders' levels, mg/dL.
    public var lowGlucoseMgdl: Int
    public var highGlucoseMgdl: Int
    /// The site change reminder's days ahead.
    public var siteChangeDays: Int

    public init(
        lowGlucose: Reminder, highGlucose: Reminder, siteChange: Reminder, mealBolus: [Reminder], afterBolus: Reminder,
        lowGlucoseMgdl: Int, highGlucoseMgdl: Int, siteChangeDays: Int
    ) {
        self.lowGlucose = lowGlucose
        self.highGlucose = highGlucose
        self.siteChange = siteChange
        self.mealBolus = mealBolus
        self.afterBolus = afterBolus
        self.lowGlucoseMgdl = lowGlucoseMgdl
        self.highGlucoseMgdl = highGlucoseMgdl
        self.siteChangeDays = siteChangeDays
    }

    /// The glucose reminder of `kind`.
    public func glucose(_ kind: PumpGlucoseReminderKind) -> Reminder {
        switch kind {
        case .low: return lowGlucose
        case .high: return highGlucose
        case .afterBolus: return afterBolus
        }
    }

    /// The level the glucose reminder of `kind` checks against, mg/dL; `nil` for the after-bolus reminder.
    public func thresholdMgdl(_ kind: PumpGlucoseReminderKind) -> Int? {
        switch kind {
        case .low: return lowGlucoseMgdl
        case .high: return highGlucoseMgdl
        case .afterBolus: return nil
        }
    }
}

/// The low-insulin alert and Auto-Off, to be saved as Tandem's Mobi app saves them: the low-insulin level first,
/// always sent, then Auto-Off with both fields marked changed.
public struct PumpAlarmsChange: Sendable, Hashable {
    public let lowInsulinUnits: Int
    public let autoOffEnabled: Bool
    public let autoOffHours: Int
    public var autoOffChanges: Int { PumpAlertRules.autoOffChanges }

    /// Nil for a value Tandem's Mobi app wouldn't offer.
    public init?(lowInsulinUnits: Int, autoOffEnabled: Bool, autoOffHours: Int) {
        guard PumpAlertRules.lowInsulinRange.contains(lowInsulinUnits),
            PumpAlertRules.autoOffHoursRange.contains(autoOffHours)
        else { return nil }
        self.lowInsulinUnits = lowInsulinUnits
        self.autoOffEnabled = autoOffEnabled
        self.autoOffHours = autoOffHours
    }
}

/// A glucose reminder to be saved (SetBGReminder), with the mask of the fields that changed from the pump's last
/// report, as Tandem's Mobi app marks them.
public struct PumpGlucoseReminderChange: Sendable, Hashable {
    public let kind: PumpGlucoseReminderKind
    public let enabled: Bool
    /// mg/dL; 0 for the after-bolus reminder, as Tandem's Mobi app sends it.
    public let thresholdMgdl: Int
    public let minutes: Int
    /// Bit 0 on or off, bit 1 the level, bit 2 the minutes.
    public let changes: Int

    /// Nil for a value Tandem's Mobi app wouldn't offer, or when nothing changed. The low and high reminders mark
    /// what differs from `current` (everything when the reminders haven't been read); the after-bolus one always
    /// marks on or off and the minutes, as Tandem's app does.
    public init?(
        kind: PumpGlucoseReminderKind, enabled: Bool, thresholdMgdl: Int?, minutes: Int, current: PumpReminders?
    ) {
        guard kind.minutesRange.contains(minutes) else { return nil }
        let threshold: Int
        if let range = kind.thresholdRange {
            guard let thresholdMgdl, range.contains(thresholdMgdl) else { return nil }
            threshold = thresholdMgdl
        } else {
            threshold = 0
        }
        var changes = 0
        if kind == .afterBolus {
            changes = 0x05
            if let read = current?.afterBolus, read.enabled == enabled, read.frequency == minutes { return nil }
        } else if let current {
            let read = current.glucose(kind)
            if read.enabled != enabled { changes |= 0x01 }
            if current.thresholdMgdl(kind) != threshold { changes |= 0x02 }
            if read.frequency != minutes { changes |= 0x04 }
            guard changes != 0 else { return nil }
        } else {
            changes = 0x07
        }
        self.kind = kind
        self.enabled = enabled
        self.thresholdMgdl = threshold
        self.minutes = minutes
        self.changes = changes
    }
}

/// A meal-bolus reminder to be saved (SetMissedMealBolusReminder): a window of the day and the days it runs.
public struct PumpMealReminderChange: Sendable, Hashable {
    /// The pump's index, 0 to 3.
    public let index: Int
    public let enabled: Bool
    public let startMinute: Int
    /// The window's end, minutes after midnight: the start plus its length, past midnight into the next day, as
    /// Tandem's Mobi app works it out.
    public let endMinute: Int
    public let days: Int
    /// Bit 0 on or off, bits 1 and 2 the start and end (both marked when either the start or the length changed,
    /// as Tandem's Mobi app marks them), bit 3 the days.
    public let changes: Int

    /// Nil for a value Tandem's Mobi app wouldn't offer, a reminder turned on for no day, or when nothing changed.
    public init?(index: Int, enabled: Bool, startMinute: Int, minutes: Int, days: Int, current: PumpReminders?) {
        guard (0..<PumpAlertRules.mealReminderCount).contains(index), (0..<1440).contains(startMinute),
            PumpAlertRules.mealWindowMinutesRange.contains(minutes), (0...PumpAlertRules.everyDay).contains(days),
            !enabled || days != 0
        else { return nil }
        var changes = 0x0F
        if let read = current?.mealBolus[safe: index] {
            changes = 0
            if read.enabled != enabled { changes |= 0x01 }
            let window = read.mealWindow
            if window?.startMinute != startMinute || window?.minutes != minutes { changes |= 0x06 }
            if read.days != days { changes |= 0x08 }
            guard changes != 0 else { return nil }
        }
        self.index = index
        self.enabled = enabled
        self.startMinute = startMinute
        self.endMinute = (startMinute + minutes) % 1440
        self.days = days
        self.changes = changes
    }
}

/// The site change reminder to be saved (SetSiteChangeReminder): on or off, how many days ahead, and the time of
/// day, every field marked changed as Tandem's Mobi app sends it.
public struct PumpSiteReminderChange: Sendable, Hashable {
    public let enabled: Bool
    public let days: Int
    public let minuteOfDay: Int
    public var changes: Int { PumpAlertRules.siteChangeChanges }

    public init?(enabled: Bool, days: Int, minuteOfDay: Int) {
        guard PumpAlertRules.siteChangeDaysRange.contains(days), (0..<1440).contains(minuteOfDay) else { return nil }
        self.enabled = enabled
        self.days = days
        self.minuteOfDay = minuteOfDay
    }

    /// The time the screen starts at for a reminder whose time the pump doesn't hold: `pumpMinute` rounded up to
    /// the half hour, as Tandem's Mobi app starts it.
    public static func startingMinute(pumpMinute: Int) -> Int { ((pumpMinute + 29) / 30 * 30) % 1440 }
}

/// How saving the low-insulin alert and Auto-Off went. Auto-Off goes only once the low-insulin level is taken, as
/// Tandem's Mobi app sends it.
public struct PumpAlarmsSave: Sendable, Hashable {
    public let lowInsulin: PumpWriteOutcome
    public let autoOff: PumpWriteOutcome

    public init(lowInsulin: PumpWriteOutcome, autoOff: PumpWriteOutcome) {
        self.lowInsulin = lowInsulin
        self.autoOff = autoOff
    }

    public static let notSent = PumpAlarmsSave(lowInsulin: .notSent, autoOff: .notSent)
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// faBolus's words for the pump's alerts and reminders. The meal-bolus reminders are the pump's own, kept apart in
/// name from faBolus's "Possible missed meal" alert, which works from glucose on the phone. The title names the
/// sounds too, since the pump sounds screen opens from this one.
public enum PumpAlertsCopy {
    public static let title = "Pump alerts, reminders and sounds"
    public static let alertsHeader = "Pump alerts"
    public static let remindersHeader = "Pump reminders"
    public static let lowInsulin = "Low insulin level"
    public static let autoOff = "Auto-Off"
    public static let autoOffAfter = "Stop after"
    public static let save = "Save"
    public static let on = "On"
    public static let off = "Off"
    public static let notRead = "Not read yet"
    public static let alertsFooter =
        "The pump alerts when the cartridge drops to this level. With Auto-Off on, the pump alerts when nothing has "
        + "been done with it for the time set, and stops insulin if no one answers."

    public static func autoOffQuestion(turningOn: Bool) -> String {
        turningOn ? "Turn on Auto-Off?" : "Turn off Auto-Off?"
    }
    public static func autoOffDetail(turningOn: Bool, hours: Int) -> String {
        let span = hours == 1 ? "1 hour" : "\(hours) hours"
        return turningOn
            ? "If \(span) pass with no button press or command from you, the pump alerts, then stops all insulin if "
                + "no one answers."
            : "The pump will no longer stop insulin after \(span) with no button press or command from you."
    }

    public static let alarmsSaved = "The pump took the new alert settings."
    public static let alarmsNotSaved = "The pump didn't take the alert settings."
    public static let autoOffNotSaved = "The pump took the low insulin level, but not the Auto-Off setting."
    public static let autoOffNotSent =
        "The pump took the low insulin level. Auto-Off wasn't sent: a bolus began, or the pump disconnected, before "
        + "it could go. Save again once that's over."

    // Why faBolus sent nothing itself: never worded as the pump saying no.
    public static let notSent = "Nothing was sent to the pump."
    public static let notSentHeld =
        "Nothing was sent: faBolus holds these changes while a bolus is under way or being set up, while another "
        + "save is still going, or while the pump isn't connected. Try again once that's over."
    public static let notSentOutOfRange = "Nothing was sent: a value is outside what the pump takes."
    public static let notSentUnchanged = "Nothing was sent: it already matches what the pump has."
    public static let notSentNotRead =
        "Nothing was sent: faBolus is still reading what the pump has. Try again once it shows."
    public static let unconfirmed = "The pump didn't answer. faBolus is reading it again to see what it has."

    // The glucose reminders.
    public static func glucoseTitle(_ kind: PumpGlucoseReminderKind) -> String {
        switch kind {
        case .low: return "Low glucose check"
        case .high: return "High glucose check"
        case .afterBolus: return "Glucose check after a bolus"
        }
    }
    public static func glucoseThresholdLabel(_ kind: PumpGlucoseReminderKind) -> String {
        kind == .high ? "When glucose is over" : "When glucose is under"
    }
    public static func glucoseMinutesLabel(_ kind: PumpGlucoseReminderKind) -> String {
        kind == .afterBolus ? "Check after" : "Remind again after"
    }
    public static func glucoseFooter(_ kind: PumpGlucoseReminderKind) -> String {
        switch kind {
        case .low:
            return "After a glucose entry under this level, the pump reminds you to check again after the time set."
        case .high:
            return "After a glucose entry over this level, the pump reminds you to check again after the time set."
        case .afterBolus: return "After each bolus, the pump reminds you to check your glucose after the time set."
        }
    }
    public static func glucoseSummary(enabled: Bool, minutes: Int, threshold: String?) -> String {
        guard enabled else { return off }
        let wait = formatDuration(TimeInterval(minutes * 60))
        return threshold.map { "\($0), \(wait)" } ?? wait
    }

    // The pump's meal-bolus reminders: named so they can't be taken for faBolus's own missed meal alert.
    public static let mealTitle = "Meal bolus pump reminders"
    public static func mealSlot(_ index: Int) -> String { "Pump reminder \(index + 1)" }
    public static let mealStart = "From"
    public static let mealLength = "For"
    public static let mealDays = "Days"
    public static let mealFooter =
        "The pump reminds you when no bolus was given during the window you set. These reminders are the pump's "
        + "own, separate from faBolus's Possible missed meal alert, which watches your glucose."
    public static let mealNeedsDay = "Choose at least one day."
    /// A reminder the pump reports on whose window can't be read as one: never shown as off.
    public static let mealOnTimeNotRead = "On, time not read"
    public static let mealWindowNotRead =
        "The pump has this reminder on, but its time couldn't be read. The time shown isn't the pump's: saving "
        + "sends it in place of whatever the pump holds."
    public static func mealSummary(enabled: Bool, start: String, end: String, days: Int) -> String {
        guard enabled else { return off }
        let when = days == PumpAlertRules.everyDay ? "Daily" : daysText(days)
        return "\(when), \(start)–\(end)"
    }
    /// The days, Monday first: "Mon, Wed".
    public static func daysText(_ days: Int) -> String {
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let picked = names.indices.filter { days & (1 << $0) != 0 }.map { names[$0] }
        return picked.isEmpty ? "No days" : picked.joined(separator: ", ")
    }
    public static let dayLetters = ["M", "T", "W", "T", "F", "S", "S"]

    // The site change reminder.
    public static let siteTitle = "Site change reminder"
    public static let siteDays = "Days from now"
    public static let siteTime = "Time of day"
    public static func siteDaysValue(_ days: Int) -> String { days == 1 ? "1 day" : "\(days) days" }
    public static let siteFooter =
        "The pump reminds you to change your infusion site after this many days, at this time."
    public static let siteOffer = "Set a site change reminder"
    public static func siteSummary(enabled: Bool, days: Int, time: String) -> String {
        enabled ? "\(siteDaysValue(days)), \(time)" : off
    }

    public static let reminderSaved = "The pump took the reminder."
    public static let reminderNotSaved = "The pump didn't take the reminder."
}
