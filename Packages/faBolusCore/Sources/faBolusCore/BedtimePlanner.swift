import Foundation

/// The bedtime notification the alert pipeline holds: its words, when it fires (`nil` at once) and when
/// it goes (the wake time).
public struct BedtimeNotice: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// What the check found.
        case report
        /// Nothing to do, for a user who asked to be told.
        case allClear
        /// Held for the time trigger, in case faBolus isn't running at bedtime to check: it fires only if no
        /// check replaced it by then.
        case couldNotCheck
    }

    public var kind: Kind
    public var title: String
    public var body: String
    /// The short form the watch shows, whose screen fits only a few words a line; `nil` shows `body`.
    public var watchBody: String?
    public var fireDate: Date?
    public var until: Date

    public init(
        kind: Kind, title: String, body: String, watchBody: String? = nil, fireDate: Date? = nil, until: Date
    ) {
        self.kind = kind
        self.title = title
        self.body = body
        self.watchBody = watchBody
        self.fireDate = fireDate
        self.until = until
    }

    /// Whether it has fired (or fires at once) by `now`.
    public func hasFired(by now: Date) -> Bool { fireDate.map { $0 <= now } ?? true }
}

/// When the bedtime check runs, and the one notice a night it may give. Pure: the caller feeds it the
/// triggers as they come and a tick now and then, and hands the alert pipeline `notice` whenever it
/// changes. Saved between launches, so a relaunch neither warns twice nor misses a trigger's edge.
///
/// - A trigger the user turned on runs the check, at most once a night: after a notice, nothing more is
///   sent until the wake time it named. A check that found nothing doesn't count as a warning, so a later
///   trigger checks again.
/// - The time trigger checks when faBolus runs within `lateWindow` after the time, and holds a fallback
///   notice for the end of that window in case it doesn't run then (the pump's link wakes it every few
///   minutes while the pump is in reach). The fallback says the check couldn't run; any check replaces
///   it.
/// - Control-IQ Sleep counts only as a change seen from another activity read within `sleepEdgeWindow`:
///   a relaunch in the middle of the night that finds Sleep on can't tell when it began, and stays quiet.
/// - A notice once shown is never reworded (that would alert again). It goes at the wake time, or sooner
///   when a fresh check finds nothing left to do.
public struct BedtimePlanner: Sendable, Hashable, Codable {
    public enum Event: Sendable, Hashable {
        /// The pump's Control-IQ activity, read at `at`.
        case controlIQ(ControlIQActivity, at: Date)
        /// Whether a Focus asks for the bedtime check, as iOS last applied its filter.
        case focus(Bool)
        /// Time passed, or the settings or readings changed.
        case tick
    }

    /// The notice to hold, if any.
    public private(set) var notice: BedtimeNotice?
    /// A notice was given for the night that ends then.
    private(set) var warnedUntil: Date?
    /// A check found nothing for the night that ends then.
    private(set) var checkedUntil: Date?
    private(set) var activity: ControlIQActivity?
    private(set) var activityAt: Date?
    private(set) var focusOn = false

    /// The time trigger's check runs this long after the time; the fallback fires at its end.
    public static let lateWindow: TimeInterval = 15 * 60
    /// A night is never longer than this: a trigger further than this before the wake time (a Focus for a
    /// nap, Sleep started in the afternoon) isn't bedtime.
    public static let longestNight: TimeInterval = 14 * 3600
    /// How recent the last other activity must be for Sleep to count as just started.
    public static let sleepEdgeWindow: TimeInterval = 3600

    public init() {}

    // Each field decodes on its own and falls back to empty, the house pattern for saved state: a field a
    // later build adds must not lose the night's warning and warn again.
    private enum CodingKeys: String, CodingKey {
        case notice, warnedUntil, checkedUntil, activity, activityAt, focusOn
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
        notice = field(.notice)
        warnedUntil = field(.warnedUntil)
        checkedUntil = field(.checkedUntil)
        activity = field(.activity)
        activityAt = field(.activityAt)
        focusOn = field(.focusOn) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(notice, forKey: .notice)
        try c.encodeIfPresent(warnedUntil, forKey: .warnedUntil)
        try c.encodeIfPresent(checkedUntil, forKey: .checkedUntil)
        try c.encodeIfPresent(activity, forKey: .activity)
        try c.encodeIfPresent(activityAt, forKey: .activityAt)
        try c.encode(focusOn, forKey: .focusOn)
    }

    /// Why the check is run.
    public enum Purpose: Sendable, Hashable {
        /// A trigger: what it finds may be sent.
        case trigger
        /// To see whether a report already shown has been dealt with.
        case recheck
    }

    /// Applies `event` at `now`. `check` runs the check for a night ending at the wake time it is given,
    /// and is called only when one is due.
    public mutating func handle(
        _ event: Event, settings: BedtimeCheckSettings, now: Date, wording: BedtimeWording,
        check: (_ wake: Date, _ purpose: Purpose) -> BedtimeReport
    ) {
        let calendar = wording.calendar
        var trigger: BedtimeCheckSettings.Trigger?
        switch event {
        case .controlIQ(let next, let at):
            if next == .sleep, let before = activity, before != .sleep, let since = activityAt,
                at.timeIntervalSince(since) <= Self.sleepEdgeWindow
            {
                trigger = .controlIQSleep
            }
            if activityAt.map({ at >= $0 }) ?? true {
                activity = next
                activityAt = at
            }
        case .focus(let on):
            if on, !focusOn { trigger = .focus }
            focusOn = on
        case .tick:
            break
        }

        if let notice, now >= notice.until { self.notice = nil }
        guard settings.isOn else {
            notice = nil
            return
        }
        // A fallback that has fired was shown: the night is warned.
        if let notice, notice.kind == .couldNotCheck, notice.hasFired(by: now) {
            warnedUntil = max(warnedUntil ?? .distantPast, notice.until)
        }

        var checked = false
        func runCheck() {
            let wake = Self.next(settings.wakeMinutes, after: now, calendar: calendar)
            guard wake.timeIntervalSince(now) <= Self.longestNight, !isWarned(at: now) else { return }
            checked = true
            let report = check(wake, .trigger)
            if !report.issues.isEmpty {
                notice = BedtimeNotice(
                    kind: .report, title: wording.title(report.issues), body: wording.body(report.issues),
                    watchBody: wording.watchBody(report.issues), until: wake)
                warnedUntil = wake
            } else if settings.sendsAllClear {
                notice = BedtimeNotice(
                    kind: .allClear, title: BedtimeWording.allClearTitle, body: BedtimeWording.allClearBody,
                    until: wake)
                warnedUntil = wake
            } else {
                checkedUntil = wake
                if notice?.kind == .couldNotCheck { notice = nil }
            }
        }

        if let trigger, settings.triggers.contains(trigger) { runCheck() }

        let night = Self.night(at: now, settings: settings, calendar: calendar)
        let timeTriggerOn = settings.triggers.contains(.time) && night.isUsable
        if timeTriggerOn, !checked, now >= night.bedtime, now < night.bedtime.addingTimeInterval(Self.lateWindow),
            !isChecked(at: now)
        {
            runCheck()
        }

        // The fallback for the night under way or next.
        let fallbackFires = night.bedtime.addingTimeInterval(Self.lateWindow)
        let pendingFallback = notice.map { $0.kind == .couldNotCheck && !$0.hasFired(by: now) } ?? false
        if timeTriggerOn, fallbackFires > now, !isWarned(at: night.bedtime), !isChecked(at: night.bedtime),
            notice == nil || pendingFallback
        {
            notice = BedtimeNotice(
                kind: .couldNotCheck, title: BedtimeWording.couldNotCheckTitle,
                body: BedtimeWording.couldNotCheckBody(settings, pump: wording.pump),
                watchBody: wording.pump.bedtimeCouldNotCheckOnWatch,
                fireDate: fallbackFires, until: night.wake)
        } else if pendingFallback, !timeTriggerOn || isChecked(at: night.bedtime) {
            notice = nil
        }

        // A report shown goes once a fresh check finds nothing left to do.
        if !checked, let shown = notice, shown.kind == .report, shown.hasFired(by: now),
            check(shown.until, .recheck).issues.isEmpty
        {
            notice = nil
        }
    }

    private func isWarned(at t: Date) -> Bool { (warnedUntil ?? .distantPast) > t }
    private func isChecked(at t: Date) -> Bool { (checkedUntil ?? .distantPast) > t }

    // MARK: - Nights

    /// A night: the time trigger's time and the wake time after it.
    struct Night: Equatable {
        var bedtime: Date
        var wake: Date
        var isUsable: Bool { wake.timeIntervalSince(bedtime) <= BedtimePlanner.longestNight }
    }

    /// The night under way at `now` (its bedtime passed, its wake time not yet), else the next one.
    static func night(at now: Date, settings: BedtimeCheckSettings, calendar: Calendar) -> Night {
        let last = previous(settings.bedtimeMinutes, atOrBefore: now, calendar: calendar)
        let wakeAfterLast = next(settings.wakeMinutes, after: last, calendar: calendar)
        if wakeAfterLast > now { return Night(bedtime: last, wake: wakeAfterLast) }
        let upcoming = next(settings.bedtimeMinutes, after: now, calendar: calendar)
        return Night(bedtime: upcoming, wake: next(settings.wakeMinutes, after: upcoming, calendar: calendar))
    }

    /// The first time after `t` the clock reads `minutes` after midnight (the next hour that exists, across a
    /// change to summer time).
    public static func next(_ minutes: Int, after t: Date, calendar: Calendar) -> Date {
        let match = DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0)
        return calendar.nextDate(after: t, matching: match, matchingPolicy: .nextTime)
            ?? t.addingTimeInterval(86400)
    }

    static func previous(_ minutes: Int, atOrBefore t: Date, calendar: Calendar) -> Date {
        let match = DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0)
        return calendar.nextDate(
            after: t.addingTimeInterval(1), matching: match, matchingPolicy: .nextTime, direction: .backward)
            ?? t.addingTimeInterval(-86400)
    }
}
