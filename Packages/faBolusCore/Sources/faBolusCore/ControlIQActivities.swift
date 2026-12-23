import Foundation

/// Control-IQ's Exercise and Sleep, started and stopped from the phone on a pump with no screen of its own,
/// following Tandem's Mobi app's Actions switches. The enable rule is the app's; the pump decides the rest.
public enum ControlIQActivities {
    /// Why the switches can't be used.
    public enum Closed: Sendable, Hashable, Codable {
        /// Control-IQ or the CGM session hasn't been read lately: not yet, or too long ago to count as current.
        case notRead
        case controlIQOff
        /// No CGM session is running. A session still starting doesn't count, as in Tandem's app.
        case noCGMSession
        case malfunction
    }

    /// Why Exercise and Sleep can't be switched, or nil when they can: Control-IQ on, a CGM session running and
    /// no malfunction, as Tandem's Mobi app enables its switches.
    public static func closed(controlIQ: ControlIQStatus?, cgmSessionActive: Bool?, malfunction: Bool) -> Closed? {
        if malfunction { return .malfunction }
        guard let controlIQ, let cgmSessionActive else { return .notRead }
        if !controlIQ.isEnabled { return .controlIQOff }
        if !cgmSessionActive { return .noCGMSession }
        return nil
    }

    /// Why the sleep schedules can't be changed, or nil when they can: Control-IQ on and no malfunction, as
    /// Tandem's Mobi app enables its card. A CGM session isn't needed.
    public static func schedulesClosed(controlIQ: ControlIQStatus?, malfunction: Bool) -> Closed? {
        if malfunction { return .malfunction }
        guard let controlIQ else { return .notRead }
        return controlIQ.isEnabled ? nil : .controlIQOff
    }
}

/// One of the two switches. Tandem's Mobi app offers no Eating Soon, so neither does faBolus.
public enum ControlIQSwitch: String, Sendable, Hashable, CaseIterable {
    case exercise, sleep

    /// The activity the pump reports while this one is on.
    public var activity: ControlIQActivity {
        switch self {
        case .exercise: return .exercise
        case .sleep: return .sleep
        }
    }

    public var other: ControlIQSwitch { self == .exercise ? .sleep : .exercise }
}

/// How starting or stopping an activity went: the write's outcome, and Control-IQ as the pump reported it in
/// the read straight after (nil when that read didn't come back).
public struct ControlIQActivityChange: Sendable, Hashable {
    public let outcome: PumpWriteOutcome
    public let after: ControlIQStatus?

    public init(outcome: PumpWriteOutcome, after: ControlIQStatus? = nil) {
        self.outcome = outcome
        self.after = after
    }
}

/// faBolus's words for Exercise and Sleep.
public enum ControlIQActivityCopy {
    public static func name(_ activity: ControlIQSwitch) -> String {
        switch activity {
        case .exercise: return "Exercise"
        case .sleep: return "Sleep"
        }
    }

    /// A switch's label while it shows a Control-IQ read too old to count as current.
    public static func old(_ activity: ControlIQSwitch) -> String { "\(name(activity)) (old)" }

    public static func closed(_ reason: ControlIQActivities.Closed) -> String {
        switch reason {
        case .notRead: return "faBolus has no recent read of Control-IQ and the CGM session from the pump."
        case .controlIQOff: return "Exercise and Sleep work only while Control-IQ is on."
        case .noCGMSession: return "Exercise and Sleep work only while a CGM session is running."
        case .malfunction: return "Not while the pump reports a malfunction."
        }
    }

    /// The last change sent hasn't been settled by a read after it yet.
    public static let waitingForPump = TempBasalCopy.waitingForPump
    public static let bolusGoing = TempBasalCopy.bolusGoing
    /// The session held the write back: a bolus began, or another change is out.
    /// The session held it back for a reason the screen didn't already show: it names them all, rather than say
    /// the pump is busy when no bolus is.
    public static let notSentBusy =
        "faBolus didn't send it: the pump is out of reach, Control-IQ or the CGM session hasn't been read recently "
        + "enough, or a bolus or another change is under way. Try again in a moment."

    /// What is on, as the pump reports it.
    public static func nowOn(_ activity: ControlIQActivity) -> String {
        switch activity {
        case .normal: return "The pump reports neither Exercise nor Sleep on."
        case .sleep: return "The pump reports Sleep on."
        case .exercise: return "The pump reports Exercise on."
        }
    }

    /// What to say after asking for `activity` to be turned `on`, from the pump's answer and the read after it.
    /// It says what the read shows, not what was asked: whether starting one ends the other is the pump's to
    /// say. `before` is the activity the pump reported before the write.
    public static func result(
        _ activity: ControlIQSwitch, on: Bool, change: ControlIQActivityChange, before: ControlIQActivity?
    ) -> String {
        let name = Self.name(activity)
        switch change.outcome {
        case .accepted:
            guard let after = change.after?.activity else {
                return "The pump took the change but didn't answer the read after it. faBolus is reading it again."
            }
            if on, after == activity.activity {
                guard before == activity.other.activity else { return "\(name) started." }
                return "\(name) started; \(Self.name(activity.other)) is off now."
            }
            if !on, after != activity.activity { return "\(name) stopped." }
            return "The pump took the change, but its next report differs. " + nowOn(after)
        case .unconfirmed:
            let read = change.after.map { " " + nowOn($0.activity) } ?? " faBolus is reading it again."
            return "The pump didn't answer, so the change may not have happened." + read
        case .refused, .notSent:
            return on ? "\(name) didn't start." : "\(name) didn't stop."
        }
    }
}

/// Control-IQ's sleep schedules, changed from the phone on a pump with no screen, following Tandem's Mobi app's
/// Sleep Schedules screens: two slots, each on or off with its days, start and end. The pump reports four;
/// Tandem's app, and so faBolus, uses the first two.
public enum SleepSchedules {
    /// The slots Tandem's Mobi app offers (its request refuses any other).
    public static let slots: ClosedRange<Int> = 0...1
    /// Start and end, minutes after midnight, any minute.
    public static let minutesRange: ClosedRange<Int> = 0...1439
    /// Every day: Monday is bit 0, Sunday bit 6.
    public static let everyDay = 0x7F

    /// What a save would refuse.
    public enum Problem: Sendable, Hashable {
        /// Start and end are the same minute. Tandem's app checks this even when turning a slot off.
        case sameTime
        /// On, with no day picked.
        case noDays
        /// On, and running at a time the other slot runs.
        case overlap
        /// A time or a day outside what the pump takes.
        case outOfRange
    }

    /// The fields that differ from the schedule last read from the pump.
    public struct Changes: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let enabled = Changes(rawValue: 1)
        public static let days = Changes(rawValue: 2)
        public static let start = Changes(rawValue: 4)
        public static let end = Changes(rawValue: 8)
    }

    public static func changes(from read: ControlIQSleepSchedule, to edit: ControlIQSleepSchedule) -> Changes {
        var changes: Changes = []
        if read.enabled != edit.enabled { changes.insert(.enabled) }
        if read.days != edit.days { changes.insert(.days) }
        if read.startMinutes != edit.startMinutes { changes.insert(.start) }
        if read.endMinutes != edit.endMinutes { changes.insert(.end) }
        return changes
    }

    /// Save may be pressed, as Tandem's app enables it: something changed, and a slot turned on has a day.
    public static func canSave(_ edit: ControlIQSleepSchedule, read: ControlIQSleepSchedule) -> Bool {
        !changes(from: read, to: edit).isEmpty && (!edit.enabled || edit.days & everyDay != 0)
    }

    /// A slot the pump has never set: it reports the same minute as start and end (midnight, as read so far), which
    /// no saved schedule can have.
    public static func neverSet(_ read: ControlIQSleepSchedule) -> Bool { read.startMinutes == read.endMinutes }

    /// Whether the times may be saved: always on a slot the pump has set; on one it has never set, only once the
    /// user has picked both (`picked` holds `.start` and `.end`). faBolus offers no times of its own: a schedule
    /// decides when Control-IQ runs Sleep.
    public static func timesChosen(read: ControlIQSleepSchedule, picked: Changes) -> Bool {
        !neverSet(read) || picked.isSuperset(of: [.start, .end])
    }

    /// Why `edit` can't be saved beside `other` (the other slot as last read), or nil when it can.
    public static func problem(_ edit: ControlIQSleepSchedule, other: ControlIQSleepSchedule?) -> Problem? {
        guard minutesRange.contains(edit.startMinutes), minutesRange.contains(edit.endMinutes),
            (0...everyDay).contains(edit.days)
        else { return .outOfRange }
        if edit.startMinutes == edit.endMinutes { return .sameTime }
        guard edit.enabled else { return nil }
        if edit.days == 0 { return .noDays }
        if let other, other.enabled, overlaps(edit, other) { return .overlap }
        return nil
    }

    /// Whether two schedules run at the same time on some day, by Tandem's app's rule: each night is a stretch of
    /// the week from its start to its end (into the next day when the end is earlier), and two overlap when
    /// either contains the other's start. Tandem's app doesn't carry Sunday night into Monday; faBolus does (by
    /// design, listed with the Mobi's limits in docs/ARCHITECTURE.md), so a Sunday night running past midnight also meets
    /// a Monday schedule: both would run on the pump at once.
    public static func overlaps(_ a: ControlIQSleepSchedule, _ b: ControlIQSleepSchedule) -> Bool {
        let week = 7 * 1440
        let first = stretches(a)
        let second = stretches(b)
        for x in first {
            for y in second {
                for shift in [-week, 0, week] {
                    let moved = (y.lowerBound + shift)...(y.upperBound + shift)
                    if x.contains(moved.lowerBound) || moved.contains(x.lowerBound) { return true }
                }
            }
        }
        return false
    }

    /// Whether the pump's slot is what was asked: a slot off is off whatever times it keeps.
    public static func same(_ read: ControlIQSleepSchedule, _ asked: ControlIQSleepSchedule) -> Bool {
        read.enabled == asked.enabled && (!asked.enabled || read == asked)
    }

    /// Whether one of `slots` that is on runs at `minute` of the week (from Monday's midnight, by the pump's own
    /// clock): from its start up to its end, a night past midnight running into the next day and Sunday's into
    /// Monday.
    public static func runs(_ slots: [ControlIQSleepSchedule], atMinuteOfWeek minute: Int) -> Bool {
        let week = 7 * 1440
        return slots.contains { slot in
            slot.enabled
                && stretches(slot).contains { night in
                    [minute, minute + week].contains { night.lowerBound <= $0 && $0 < night.upperBound }
                }
        }
    }

    /// Each night of a schedule as minutes of the week from Monday's midnight.
    private static func stretches(_ s: ControlIQSleepSchedule) -> [ClosedRange<Int>] {
        (0..<7).filter { s.days & (1 << $0) != 0 }.map { day in
            let start = day * 1440 + s.startMinutes
            let end = day * 1440 + s.endMinutes + (s.endMinutes < s.startMinutes ? 1440 : 0)
            return start...end
        }
    }
}

/// How a sleep schedule save went: the write's outcome, and the slot as the pump reported it in the read
/// straight after (nil when that read didn't come back).
public struct SleepScheduleSave: Sendable, Hashable {
    public let outcome: PumpWriteOutcome
    public let after: ControlIQSleepSchedule?

    public init(outcome: PumpWriteOutcome, after: ControlIQSleepSchedule? = nil) {
        self.outcome = outcome
        self.after = after
    }
}

/// faBolus's words for the sleep schedules.
public enum SleepScheduleCopy {
    public static let title = "Sleep Schedules"
    public static func slot(_ slot: Int) -> String { "Schedule \(slot + 1)" }
    public static let on = "On"
    public static let off = "Off"
    public static let start = "Starts"
    public static let end = "Ends"
    public static let days = "Days"
    public static let everyDay = "Every day"
    public static let save = "Save"
    public static let controlIQOff = "Control-IQ off"
    public static let footer =
        "Control-IQ uses Sleep during these hours on the days picked. Turning a schedule off keeps its times."
    /// A slot the pump has never set, before the user has picked both times.
    public static let pickTimes = "Pick a start and an end time to save this schedule."

    public static func problem(_ problem: SleepSchedules.Problem) -> String {
        switch problem {
        case .sameTime: return "A schedule can't start and end at the same minute. Pick another time."
        case .noDays: return "Pick at least one day."
        case .overlap: return "This would run at a time your other schedule runs. Change the days or the times."
        case .outOfRange: return "The pump doesn't take that time or day."
        }
    }

    public static func closed(_ reason: ControlIQActivities.Closed) -> String {
        switch reason {
        case .notRead, .noCGMSession: return "faBolus has no recent read of Control-IQ from the pump."
        case .controlIQOff: return "Sleep schedules work only while Control-IQ is on."
        case .malfunction: return "Not while the pump reports a malfunction."
        }
    }

    /// The days a schedule runs, Monday first, in `calendar`'s short names, or "Every day".
    public static func days(_ mask: Int, calendar: Calendar = .autoupdatingCurrent) -> String {
        if mask & SleepSchedules.everyDay == SleepSchedules.everyDay { return everyDay }
        // Calendar's names run Sunday first; the pump's bits run Monday 0 to Sunday 6.
        let names = calendar.shortWeekdaySymbols
        guard names.count == 7 else { return "" }
        let mondayFirst = Array(names[1...]) + [names[0]]
        return (0..<7).filter { mask & (1 << $0) != 0 }.map { mondayFirst[$0] }.joined(separator: ", ")
    }

    /// A time of day by the pump's clock, which has no time zone.
    public static func clock(_ minutes: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        return Date(timeIntervalSince1970: TimeInterval((minutes % 1440) * 60)).formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: utc))
    }

    /// One line for a slot: "Off", or its days and times.
    public static func summary(_ s: ControlIQSleepSchedule, calendar: Calendar = .autoupdatingCurrent) -> String {
        guard s.enabled, s.days & SleepSchedules.everyDay != 0 else { return off }
        let locale = calendar.locale ?? .autoupdatingCurrent
        return "\(days(s.days, calendar: calendar)), \(clock(s.startMinutes, locale: locale))–"
            + clock(s.endMinutes, locale: locale)
    }

    /// What to say after a save of `asked` into `slot`, from the pump's answer and the read after it.
    public static func result(slot: Int, asked: ControlIQSleepSchedule, save: SleepScheduleSave) -> String {
        let name = Self.slot(slot)
        switch save.outcome {
        case .accepted:
            guard let after = save.after else {
                return "The pump took \(name) but didn't answer the read after it. faBolus is reading it again."
            }
            if SleepSchedules.same(after, asked) { return "\(name) saved." }
            return "The pump took \(name), but now reports it as: \(summary(after))."
        case .unconfirmed:
            let read =
                save.after.map { " The pump now reports it as: \(summary($0))." } ?? " faBolus is reading it again."
            return "The pump didn't answer, so \(name) may not have changed." + read
        case .refused, .notSent: return "\(name) wasn't saved."
        }
    }
}
