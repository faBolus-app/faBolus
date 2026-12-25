import Foundation

/// Control-IQ's Exercise and Sleep following an iPhone Focus, on a pump whose activities are switched from the
/// phone. The faBolus Focus filter asks for Sleep or Exercise while its Focus is on; this decides what to send
/// and when, and what to tell the user. The write itself is the Actions switch's
/// (`AppModel.setControlIQActivity`), with the same checks and the same policy.
///
/// The rules:
/// - A Focus turning on asks for its activity. faBolus starts it once the pump is connected and the checks pass,
///   and only while the Focus lasts: a start still waiting when the Focus ends is dropped, never sent late.
/// - A Focus turning off stops the activity only if faBolus started it for the Focus. One the user started, or a
///   sleep schedule did, or one already running when the Focus began, is left alone. A stop waits for the pump
///   like a start, since the Focus is over either way, and the user is told once if it still waits
///   `stopNoticeAfter` after the Focus ended (`overdueNotice`): by a notice the OS holds for then, in case iOS has
///   the app suspended, which the app's own replaces while it runs, shortly before that time.
/// - The pump's report rules. A write the pump didn't confirm, or took while its next report says otherwise, is
///   sent once more after a report says it didn't take, then given up and said so.
/// - A Focus asking for both is refused, and the user told: the pump runs one activity at a time, and faBolus
///   doesn't pick one for them. It counts as asking for neither.
/// - Nothing follows a Focus until the user turns it on in faBolus. While it is off, nothing is wished or sent,
///   and what faBolus started is no longer counted as its own.
///
/// Saved with the settings so a relaunch keeps what faBolus started and what is still waiting.
public struct ControlIQFocusPlanner: Sendable, Hashable, Codable {
    /// What the Focus filter iOS last applied asks for.
    public struct Asks: Sendable, Hashable {
        public var sleep: Bool
        public var exercise: Bool

        public init(sleep: Bool = false, exercise: Bool = false) {
            self.sleep = sleep
            self.exercise = exercise
        }

        /// Both switches are on, which faBolus refuses.
        public var both: Bool { sleep && exercise }

        /// Whether the Focus asks for `activity`: never while it asks for both.
        public func asks(_ activity: ControlIQSwitch) -> Bool {
            switch activity {
            case .sleep: return sleep && !exercise
            case .exercise: return exercise && !sleep
            }
        }
    }

    /// Why a wish can't be sent now.
    public enum Waiting: Sendable, Hashable, Codable {
        case notConnected
        /// The Actions switches are closed for this reason.
        case closed(ControlIQActivities.Closed)
        /// The phone is read-only.
        case notAllowed
        /// A bolus is going or may be, which the write would wait behind.
        case bolus
        /// The last change to Exercise, Sleep or a sleep schedule isn't settled by a read yet.
        case busy
        /// iOS hasn't told this process which Focus is on lately (`focusReadFor`): a start saved by an earlier
        /// process, or one that waited long for the pump, may be for a Focus that has ended since. Not told: the
        /// app asks iOS again (`Step.needsFocusRead`), and it passes as soon as the filter is read.
        case focusUnknown
    }

    /// The app's state, as the planner needs it.
    public struct Conditions: Sendable, Hashable {
        /// The pump's activities are switched from the phone. Without it nothing is wished or sent.
        public var offered: Bool
        /// The user has turned on following a Focus in faBolus. Without it nothing is wished or sent.
        public var enabled: Bool
        /// The activity as the pump last reported it, and when that report came; nil before the first.
        public var activity: ControlIQActivity?
        public var readAt: Date?
        /// Why the Actions switch couldn't send now, or nil when it could.
        public var waiting: Waiting?
        /// When iOS last told this process which Focus is on (the filter ran, or was read back); nil before it has.
        public var focusReadAt: Date?
        /// A sleep schedule is on: it may end a Sleep faBolus started.
        public var scheduleOn: Bool
        /// One of the pump's sleep schedules runs now by its own clock, so Sleep is the pump's to keep: false
        /// when that isn't known.
        public var scheduleRunsNow: Bool

        public init(
            offered: Bool, enabled: Bool, activity: ControlIQActivity?, readAt: Date?, waiting: Waiting?,
            focusReadAt: Date?, scheduleOn: Bool = false, scheduleRunsNow: Bool = false
        ) {
            self.offered = offered
            self.enabled = enabled
            self.activity = activity
            self.readAt = readAt
            self.waiting = waiting
            self.focusReadAt = focusReadAt
            self.scheduleOn = scheduleOn
            self.scheduleRunsNow = scheduleRunsNow
        }
    }

    /// A write to make now: start (`on`) or stop `activity`.
    public struct Send: Sendable, Hashable {
        public let activity: ControlIQSwitch
        public let on: Bool

        public init(_ activity: ControlIQSwitch, on: Bool) {
            self.activity = activity
            self.on = on
        }
    }

    /// Something to tell the user: in the logbook always, and as a notice when it is a failure.
    public struct Report: Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            /// faBolus started it for the Focus.
            case started
            /// faBolus stopped what it started, as the Focus ended.
            case stopped
            /// It was already on as the Focus began: nothing sent, and it is left on when the Focus ends.
            case alreadyOn
            /// It had already ended when faBolus went to stop it.
            case alreadyOff
            /// It can't be sent yet, for this reason; faBolus keeps trying.
            case waiting(Waiting)
            /// The Focus ended before a waiting start could be sent: nothing was sent.
            case dropped
            /// The pump refused it.
            case refused
            /// Sent twice without the pump's report showing it took.
            case notConfirmed
            /// The Focus asks for both, so neither was started.
            case bothAsked
            /// iOS gave no answer on which Focus is on: a start waits (`on`), or what faBolus started may run on
            /// past a Focus that has ended (not `on`).
            case focusUnanswered
            /// The other activity runs and isn't faBolus's, so this one wasn't started: the pump runs one at a time,
            /// and faBolus doesn't end the user's with no tap.
            case otherOn
            /// The Focus ended while one of the pump's sleep schedules runs: Sleep is left on for it, and is no
            /// longer faBolus's. A notice says so: whether the pump ends, at the schedule's end, a Sleep that
            /// faBolus started isn't known, and nothing else would tell the user it was left on.
            case leftForSchedule
            /// The stop still waits `stopNoticeAfter` after the Focus ended, for this reason when one is known: what
            /// faBolus started runs on past the Focus, and nothing else would tell the user.
            case stopOverdue(Waiting?)
            /// How a write ended that was out as the user turned Focus and Shortcuts off: nothing follows it.
            case turnedOffMeanwhile(PumpWriteOutcome)
        }

        /// What the Focus asked for didn't happen, or won't: the only reports that post a notice. Everything else
        /// (started, stopped, left as it was, waiting) goes in the logbook alone, and shows in the Actions tab.
        public var isFailure: Bool {
            switch kind {
            case .refused, .notConfirmed, .dropped, .bothAsked, .otherOn, .focusUnanswered, .leftForSchedule,
                .stopOverdue:
                return true
            case .started, .stopped, .alreadyOn, .alreadyOff, .waiting, .turnedOffMeanwhile: return false
            }
        }

        public let activity: ControlIQSwitch
        /// Whether the wish was to start it.
        public let on: Bool
        public let kind: Kind
        /// A sleep schedule is on and may end a Sleep started for the Focus before the Focus does.
        public let scheduleMayEnd: Bool

        public init(_ activity: ControlIQSwitch, on: Bool, kind: Kind, scheduleMayEnd: Bool = false) {
            self.activity = activity
            self.on = on
            self.kind = kind
            self.scheduleMayEnd = scheduleMayEnd
        }
    }

    /// The notice held for a stop still waiting after its Focus ended, withdrawn once it no longer waits.
    public enum OverdueNotice: Sendable, Hashable {
        /// The OS holds it for this time, in case iOS has faBolus suspended then. Kept past that time, as what the
        /// user was told, when faBolus looks only after it.
        case scheduled(Date)
        /// faBolus told it itself before that time, for this reason when one is known; it replaced the OS's.
        case told(Waiting?)
    }

    /// How an overdue stop was told.
    enum OverdueTold: Sendable, Hashable, Codable {
        /// By faBolus's own notice, before the OS-held one's time.
        case byApp(Waiting?)
        /// By the OS-held notice, whose time had passed when faBolus looked: in the logbook alone.
        case byOS
    }

    /// What to do now: at most one write, and what to tell.
    public struct Step: Sendable, Hashable {
        public var send: Send?
        public var reports: [Report]
        /// A start waits only for iOS to say again which Focus is on: the app should ask it.
        public var needsFocusRead: Bool

        public init(send: Send? = nil, reports: [Report] = [], needsFocusRead: Bool = false) {
            self.send = send
            self.reports = reports
            self.needsFocusRead = needsFocusRead
        }
    }

    /// One activity's state.
    struct Track: Sendable, Hashable, Codable {
        /// The Focus asks for it, as last seen.
        var asked = false
        /// What faBolus means to do: start (true) or stop (false); nil for nothing.
        var wish: Bool?
        /// Writes sent for this wish.
        var sends = 0
        /// When the last one was decided, then when its answer came, so only a report after the answer can say it
        /// didn't take: one read while the write still waited its turn behind others is from before it.
        var sentAt: Date?
        /// `sentAt` before the write out was decided, put back if that write never reached the pump.
        var sentBefore: Date?
        /// A write is out.
        var sending = false
        /// The last write's answer said nothing sure; the next report after it settles it.
        var awaitingRead = false
        /// The user has been told this wish is waiting; told once per wish.
        var toldWaiting = false
        /// faBolus started it for the Focus and it hasn't ended since.
        var startedByFocus = false
        /// A start of faBolus's reached the pump, or may have, and no report since shows the activity off. Kept
        /// across Focus edges, which reset the wish and its count: a start that takes after them is still
        /// faBolus's, to stop when the Focus ends, never one "already on".
        var startOut = false
        /// When the stop wished as the Focus last ended falls overdue (`stopNoticeAfter` after it ended), the
        /// OS-held notice's time. Nil with no such stop: while the Focus is on, once the wish settles or is
        /// dropped, and once a write it sent at or after its check has been answered.
        var stopOverdueAt: Date?
        /// How the overdue stop was told; nil while it hasn't been.
        var overdueTold: OverdueTold?
    }

    /// How many writes one wish gets: the first, and one more after a report says it didn't take.
    public static let maxSends = 2

    /// How long iOS's word on which Focus is on counts for a start. iOS promises no order or timing for the
    /// filter's runs, and one may never reach a process that is suspended, so a start that waited longer for the
    /// pump goes only once iOS says again that its Focus is still on.
    public static let focusReadFor: TimeInterval = 5 * 60

    /// How long after its Focus ended a stop may wait before the user is told. A short wait for the pump to
    /// reconnect is normal; an activity running on unseen long after the Focus is a failure.
    public static let stopNoticeAfter: TimeInterval = 15 * 60

    /// How long before the OS-held notice's time faBolus, while it runs, tells an overdue stop itself. Its own
    /// notice must reach the alerts while the OS still holds the other unshown: a request posted under the
    /// identifier of one already shown alerts again. A timer waking late and the alerts' queue fit well inside.
    public static let overdueToldAhead: TimeInterval = 60

    var sleep = Track()
    var exercise = Track()
    /// The Focus asks for both, as last seen: refused once per Focus.
    var bothAsked = false
    /// The activity whose write was out as the user turned Focus and Shortcuts off, until its answer comes.
    var lastOut: ControlIQSwitch?

    public init() {}

    /// faBolus started `activity` for the Focus and it hasn't ended since.
    public func startedByFocus(_ activity: ControlIQSwitch) -> Bool { track(activity).startedByFocus }

    /// What faBolus means to do for `activity` and hasn't yet: start (true) or stop (false).
    public func pending(_ activity: ControlIQSwitch) -> Bool? { track(activity).wish }

    /// When the app should look again for a stop still waiting untold, with nothing else to wake it while the pump
    /// is out of reach: `overdueToldAhead` before its OS-held notice's time. Nil when none waits untold, and while
    /// its write is out (its answer brings the next update). An update at or after this time tells the stop or
    /// gives it a later time, so it never comes back for a time that has passed.
    public var overdueCheckAt: Date? {
        ControlIQSwitch.allCases.compactMap { activity -> Date? in
            let t = track(activity)
            guard t.wish == false, !t.sending, t.overdueTold == nil, let due = t.stopOverdueAt else { return nil }
            return due.addingTimeInterval(-Self.overdueToldAhead)
        }.min()
    }

    /// The notice to hold for `activity`'s stop while it waits after its Focus ended; nil with none.
    public func overdueNotice(_ activity: ControlIQSwitch) -> OverdueNotice? {
        let t = track(activity)
        guard t.wish == false, let due = t.stopOverdueAt else { return nil }
        if case .byApp(let why)? = t.overdueTold { return .told(why) }
        return .scheduled(due)
    }

    /// What to tell when iOS gives no answer on which Focus is on: each start still waiting for it, and each
    /// activity faBolus started (or may have) that would run on unseen if the Focus ended while no process ran.
    public func unanswered() -> [Report] {
        ControlIQSwitch.allCases.compactMap { activity in
            let t = track(activity)
            if t.wish == true { return Report(activity, on: true, kind: .focusUnanswered) }
            if t.wish == nil, t.startedByFocus || t.startOut {
                return Report(activity, on: false, kind: .focusUnanswered)
            }
            return nil
        }
    }

    /// Whether a write is out.
    public var isSending: Bool { sleep.sending || exercise.sending }

    /// The pump changed (unpaired, or another paired): nothing faBolus started or meant to send was on this one.
    /// The Focus is still followed, so one already on starts nothing on the new pump until it turns on again.
    public func forgettingThePump() -> ControlIQFocusPlanner {
        var next = ControlIQFocusPlanner()
        next.sleep.asked = sleep.asked
        next.exercise.asked = exercise.asked
        next.bothAsked = bothAsked
        return next
    }

    /// The user changed `activity` another way (a Shortcuts action), turning it `on` or off: what faBolus meant to
    /// do with it for the Focus is dropped, so a retry can't undo the user's change, and whatever runs now is the
    /// user's, never faBolus's to stop when the Focus ends. A start also drops a start of the other activity still
    /// waiting, which would end the user's. The Focus is still followed: only its next edge acts again.
    public mutating func userChanged(_ activity: ControlIQSwitch, on: Bool) {
        modify(activity) {
            $0.wish = nil
            $0.sends = 0
            $0.sending = false
            $0.awaitingRead = false
            $0.toldWaiting = false
            $0.startedByFocus = false
            $0.startOut = false
        }
        guard on, let other = ControlIQSwitch.allCases.first(where: { $0 != activity }), track(other).wish == true
        else { return }
        modify(other) {
            $0.wish = nil
            $0.sends = 0
            $0.sending = false
            $0.awaitingRead = false
            $0.toldWaiting = false
        }
    }

    /// After a relaunch: a write that was out when the last process ended may or may not have reached the pump.
    /// The next report settles it, as for a write the pump didn't answer.
    public func relaunched() -> ControlIQFocusPlanner {
        var next = self
        next.lastOut = nil
        for activity in ControlIQSwitch.allCases where next.track(activity).sending {
            next.modify(activity) {
                $0.sending = false
                $0.awaitingRead = true
            }
        }
        return next
    }

    /// The Focus filter or the app's state changed: what to send and tell now.
    public mutating func update(asks: Asks, conditions: Conditions, now: Date) -> Step {
        guard conditions.enabled else {
            // Off in faBolus: everything is forgotten, but the Focus is still followed, so turning it on during a
            // Focus doesn't act on an edge from before. Only a Focus turning on afterwards starts anything. A write out
            // may still reach the pump: how it went is told when its answer comes (`sent`), and nothing more follows it.
            var next = ControlIQFocusPlanner()
            next.lastOut = lastOut ?? ControlIQSwitch.allCases.first { track($0).sending }
            for activity in ControlIQSwitch.allCases { next.modify(activity) { $0.asked = asks.asks(activity) } }
            next.bothAsked = asks.both
            self = next
            return Step()
        }
        var reports: [Report] = []
        if asks.both != bothAsked {
            bothAsked = asks.both
            if asks.both, conditions.offered { reports.append(Report(.sleep, on: true, kind: .bothAsked)) }
        }
        for activity in ControlIQSwitch.allCases {
            focus(activity, asked: asks.asks(activity), offered: conditions.offered, now: now, into: &reports)
        }
        return advance(conditions, now: now, into: reports)
    }

    /// The write `send` went with `change`. `conditions` are the app's after it.
    public mutating func sent(
        _ send: Send, change: ControlIQActivityChange, conditions: Conditions, now: Date
    ) -> Step {
        // Turned off since it went: how it ended is told, and it is no longer faBolus's to follow. Or the pump changed.
        if lastOut == send.activity {
            lastOut = nil
            guard change.outcome != .notSent else { return Step() }
            return Step(reports: [Report(send.activity, on: send.on, kind: .turnedOffMeanwhile(change.outcome))])
        }
        guard conditions.enabled, track(send.activity).sending else { return Step() }
        var reports: [Report] = []
        let wanted = track(send.activity).wish == send.on
        modify(send.activity) {
            $0.sending = false
            switch change.outcome {
            case .notSent:
                // Nothing reached the pump: it waits for the checks again, with its sends as they were, and the
                // pump's reports count as they did. A stop wished only because this start might take has nothing
                // to stop now.
                $0.sends = max(0, $0.sends - 1)
                $0.sentAt = $0.sentBefore
                if send.on, $0.wish == false, !$0.startedByFocus, !$0.startOut, $0.sends == 0 {
                    $0.wish = nil
                }
            case .refused:
                $0.sentAt = now
                guard wanted else { break }
                $0.wish = nil
                // A stop refused leaves the activity running: the user was told, and it is theirs from now.
                if !send.on { $0.startedByFocus = false }
            case .accepted, .unconfirmed:
                $0.sentAt = now
                if change.after == nil { $0.awaitingRead = true }
                if send.on { $0.startOut = true }
            }
        }
        if change.outcome == .refused, wanted {
            reports.append(Report(send.activity, on: send.on, kind: .refused))
        }
        var conditions = conditions
        if let after = change.after?.activity {
            // The read straight after the write is the freshest there is.
            reconcile(send.activity, activity: after, fresh: true, scheduleOn: conditions.scheduleOn, into: &reports)
            // The app's copy of the pump may not have caught up with it yet: a stop of Exercise just made must not
            // read as Exercise still on when Sleep's start is picked next. Not fresh for settling anything else.
            conditions.activity = after
            conditions.readAt = now
        }
        // A write the session held back goes again on the next update, not at once: the session checks its own
        // state, which the app's may not have caught up with yet, and sending again now would only loop.
        return advance(conditions, now: now, into: reports, mayWrite: change.outcome != .notSent)
    }

    // MARK: - Steps

    private mutating func focus(
        _ activity: ControlIQSwitch, asked: Bool, offered: Bool, now: Date, into reports: inout [Report]
    ) {
        let t = track(activity)
        guard asked != t.asked else { return }
        modify(activity) {
            $0.asked = asked
            $0.stopOverdueAt = nil
            $0.overdueTold = nil
        }
        if asked {
            // On a pump managed elsewhere, nothing is wished; the Focus is still followed, so a pump offered later
            // doesn't act on an edge it never saw.
            guard offered else { return }
            modify(activity) {
                $0.wish = true
                $0.sends = 0
                $0.awaitingRead = false
                $0.toldWaiting = false
            }
            return
        }
        // A start that went out unconfirmed may have taken: it is stopped if the pump reports it on.
        let startMayHaveTaken = (t.wish == true && (t.sends > 0 || t.sending)) || t.startOut
        if t.wish == true, t.sends == 0, !t.sending, t.toldWaiting {
            reports.append(Report(activity, on: true, kind: .dropped))
        }
        modify(activity) {
            if $0.startedByFocus || startMayHaveTaken {
                $0.wish = false
                $0.sends = 0
                $0.awaitingRead = false
                $0.toldWaiting = false
                // Only an ending gives a stop its time: one wished again later, with no new edge, would be
                // overdue at once, with a time that is no longer true.
                $0.stopOverdueAt = now.addingTimeInterval(Self.stopNoticeAfter)
            } else {
                $0.wish = nil
            }
        }
    }

    /// Settles each wish against the pump's report, picks the next write, then tells of a stop overdue.
    private mutating func advance(
        _ conditions: Conditions, now: Date, into reports: [Report], mayWrite: Bool = true
    ) -> Step {
        var step = settleAndPick(conditions, now: now, into: reports, mayWrite: mayWrite)
        // A stop settled or dropped is no longer overdue, and its notice goes.
        for activity in ControlIQSwitch.allCases where track(activity).wish != false {
            modify(activity) {
                $0.stopOverdueAt = nil
                $0.overdueTold = nil
            }
        }
        tellOverdueStops(waiting: conditions.waiting, now: now, into: &step.reports)
        return step
    }

    /// A stop still not sent, or sent before its check and still unsettled, `overdueToldAhead` before its OS-held
    /// notice's time: told once. Before that time by faBolus's own notice, which replaces the OS's still unshown;
    /// after it in the logbook alone, as the OS's has told the user. One whose write is out waits for its answer;
    /// one sent since the check has as long again to settle, as its answer may never come (the pump out of reach).
    private mutating func tellOverdueStops(waiting: Waiting?, now: Date, into reports: inout [Report]) {
        for activity in ControlIQSwitch.allCases {
            let t = track(activity)
            guard t.wish == false, !t.sending, t.overdueTold == nil, let due = t.stopOverdueAt else { continue }
            let check = due.addingTimeInterval(-Self.overdueToldAhead)
            guard now >= check else { continue }
            if let sentAt = t.sentAt, sentAt >= check {
                modify(activity) { $0.stopOverdueAt = sentAt.addingTimeInterval(Self.stopNoticeAfter) }
                continue
            }
            modify(activity) { $0.overdueTold = now < due ? .byApp(waiting) : .byOS }
            reports.append(Report(activity, on: false, kind: .stopOverdue(waiting)))
        }
    }

    /// Settles each wish against the pump's report, then picks the next write: stops before starts.
    private mutating func settleAndPick(
        _ conditions: Conditions, now: Date, into reports: [Report], mayWrite: Bool
    ) -> Step {
        var reports = reports
        if let activity = conditions.activity {
            for each in ControlIQSwitch.allCases {
                let t = track(each)
                let fresh = conditions.readAt.map { read in t.sentAt.map { read > $0 } ?? true } ?? false
                reconcile(each, activity: activity, fresh: fresh, scheduleOn: conditions.scheduleOn, into: &reports)
            }
        }
        // A Sleep stop still due while one of the pump's own schedules runs would end the night the schedule
        // keeps, so it is dropped and the Sleep left to the schedule. Whatever started it, the schedule wants it.
        if conditions.scheduleRunsNow, track(.sleep).wish == false, !track(.sleep).sending {
            modify(.sleep) {
                $0.wish = nil
                $0.sends = 0
                $0.awaitingRead = false
                $0.toldWaiting = false
                $0.startedByFocus = false
                $0.startOut = false
            }
            reports.append(Report(.sleep, on: false, kind: .leftForSchedule))
        }
        guard conditions.offered, !isSending else { return Step(reports: reports) }
        let focusRecent = conditions.focusReadAt.map { now.timeIntervalSince($0) <= Self.focusReadFor } ?? false
        var needsFocusRead = false
        let order =
            ControlIQSwitch.allCases.filter { track($0).wish == false }
            + ControlIQSwitch.allCases.filter { track($0).wish == true }
        for activity in order {
            let t = track(activity)
            guard let wish = t.wish, !t.awaitingRead else { continue }
            let waiting = conditions.waiting ?? (wish && !focusRecent ? .focusUnknown : nil)
            if let waiting {
                if waiting == .focusUnknown { needsFocusRead = true }
                // The last change is settled by the next read, moments later: nothing to say.
                if waiting != .focusUnknown, waiting != .busy, !t.toldWaiting {
                    modify(activity) { $0.toldWaiting = true }
                    reports.append(Report(activity, on: wish, kind: .waiting(waiting)))
                }
                continue
            }
            if wish, let other = ControlIQSwitch.allCases.first(where: { $0 != activity }),
                conditions.activity == other.activity, !track(other).startedByFocus, track(other).wish != false
            {
                modify(activity) {
                    $0.wish = nil
                    $0.toldWaiting = false
                }
                reports.append(Report(activity, on: true, kind: .otherOn))
                continue
            }
            guard mayWrite else { continue }
            modify(activity) {
                $0.sending = true
                $0.sends += 1
                $0.sentBefore = $0.sentAt
                $0.sentAt = now
            }
            return Step(send: Send(activity, on: wish), reports: reports, needsFocusRead: needsFocusRead)
        }
        return Step(reports: reports, needsFocusRead: needsFocusRead)
    }

    /// One activity against the pump's report. Only a report from after the last write (`fresh`) settles
    /// anything: one from before it can't say whether the write took, nor that something ended since.
    private mutating func reconcile(
        _ activity: ControlIQSwitch, activity reported: ControlIQActivity, fresh: Bool, scheduleOn: Bool,
        into reports: inout [Report]
    ) {
        let t = track(activity)
        guard !t.sending, fresh else { return }
        let on = reported == activity.activity
        // Off after faBolus's start: that start didn't take, or has ended since.
        if !on, t.startOut { modify(activity) { $0.startOut = false } }
        // Ended by the user, a schedule or the pump: no longer faBolus's to stop.
        if t.startedByFocus, !on, t.wish == nil {
            modify(activity) { $0.startedByFocus = false }
        }
        guard let wish = t.wish else {
            // A start given up as not confirmed that shows on after all (the report lagged the write): faBolus's
            // while the Focus lasts, and stopped if the Focus has ended.
            guard on, t.startOut else { return }
            if t.asked {
                modify(activity) {
                    $0.startedByFocus = true
                    $0.startOut = false
                }
                reports.append(
                    Report(activity, on: true, kind: .started, scheduleMayEnd: activity == .sleep && scheduleOn))
            } else {
                modify(activity) {
                    $0.wish = false
                    $0.sends = 0
                    $0.awaitingRead = false
                    $0.toldWaiting = false
                }
            }
            return
        }
        if on == wish {
            // A start of faBolus's that took counts as its own though a Focus edge reset the count meanwhile.
            let ours = t.sends > 0 || (wish && t.startOut)
            modify(activity) {
                $0.wish = nil
                $0.awaitingRead = false
                $0.startedByFocus = wish && ($0.startedByFocus || ours)
                if on { $0.startOut = false }
            }
            let kind: Report.Kind?
            if wish {
                // Still on from an earlier Focus whose stop hadn't gone yet: still faBolus's, nothing new to say.
                kind = ours ? .started : (t.startedByFocus ? nil : .alreadyOn)
            } else {
                // A start that may have taken as the Focus ended, and didn't, has nothing to say.
                kind = ours ? .stopped : (t.startedByFocus ? .alreadyOff : nil)
            }
            let scheduleMayEnd = wish && ours && activity == .sleep && scheduleOn
            if let kind { reports.append(Report(activity, on: wish, kind: kind, scheduleMayEnd: scheduleMayEnd)) }
            return
        }
        // Not there yet: the last write didn't take.
        guard t.sends > 0 else { return }
        modify(activity) { $0.awaitingRead = false }
        if t.sends >= Self.maxSends {
            modify(activity) {
                $0.wish = nil
                // The report may lag the write: a later one showing it on makes it faBolus's after all.
                if wish { $0.startOut = true }
            }
            reports.append(Report(activity, on: wish, kind: .notConfirmed))
        }
    }

    // MARK: - Tracks

    func track(_ activity: ControlIQSwitch) -> Track {
        switch activity {
        case .sleep: return sleep
        case .exercise: return exercise
        }
    }

    private mutating func modify(_ activity: ControlIQSwitch, _ change: (inout Track) -> Void) {
        switch activity {
        case .sleep: change(&sleep)
        case .exercise: change(&exercise)
        }
    }
}

/// faBolus's words for Exercise and Sleep following a Focus: each report's notice and logbook entry.
public enum ControlIQFocusCopy {
    /// The Focus filter's switches, and the Actions tab's lines.
    public static func filterSwitch(_ activity: ControlIQSwitch) -> String {
        "Control-IQ \(ControlIQActivityCopy.name(activity))"
    }

    public static func title(_ report: ControlIQFocusPlanner.Report) -> String {
        let name = filterSwitch(report.activity)
        switch report.kind {
        case .started: return "\(name) on"
        case .stopped: return "\(name) off"
        case .alreadyOn: return "\(name) already on"
        case .alreadyOff: return "\(name) already off"
        case .waiting: return "\(name) waiting"
        case .dropped: return "\(name) not started"
        case .refused: return report.on ? "\(name) not started" : "\(name) not stopped"
        case .notConfirmed: return "\(name) not confirmed"
        case .bothAsked: return "Control-IQ Focus not followed"
        case .leftForSchedule: return "\(name) left on"
        case .otherOn: return "\(name) not started"
        case .focusUnanswered: return "\(name): Focus unknown"
        case .stopOverdue: return "\(name) not stopped yet"
        case .turnedOffMeanwhile(.accepted): return report.on ? "\(name) on" : "\(name) off"
        case .turnedOffMeanwhile(.unconfirmed): return "\(name) not confirmed"
        case .turnedOffMeanwhile: return report.on ? "\(name) not started" : "\(name) not stopped"
        }
    }

    public static func body(_ report: ControlIQFocusPlanner.Report) -> String {
        let name = ControlIQActivityCopy.name(report.activity)
        switch report.kind {
        case .started:
            let base = "Started for your Focus. faBolus stops it when the Focus ends."
            return report.scheduleMayEnd ? base + " A sleep schedule on the pump may end it sooner." : base
        case .stopped:
            return "Your Focus ended, so faBolus stopped \(name)."
        case .alreadyOn:
            return "\(name) was on before your Focus began, so faBolus sent nothing and will leave it on."
        case .alreadyOff:
            return "\(name) had ended before your Focus did, so there was nothing to stop."
        case .waiting(let why):
            let verb = report.on ? "start" : "stop"
            let until = "faBolus will \(verb) \(name) once \(condition(why))."
            return report.on ? until + " Nothing is sent after your Focus ends." : until
        case .dropped:
            return "Your Focus ended before \(name) could start, so nothing was sent."
        case .refused:
            return report.on
                ? "The pump refused to start \(name) for your Focus."
                : "The pump refused to stop \(name). Stop it on the Pump tab if you want it off."
        case .notConfirmed:
            let verb = report.on ? "started" : "stopped"
            return "faBolus tried twice, and the pump still doesn't report \(name) \(verb). Check the Pump tab."
        case .focusUnanswered:
            return report.on
                ? "iOS didn't say whether your Focus is still on, so faBolus hasn't started \(name). It asks again "
                    + "when you open faBolus."
                : "iOS didn't say whether your Focus is still on, so faBolus can't tell whether to stop \(name). "
                    + "Stop it on the Pump tab if you want it off."
        case .otherOn:
            let other = ControlIQActivityCopy.name(report.activity == .sleep ? .exercise : .sleep)
            return "\(other) is on, and the pump runs one at a time, so faBolus left it and didn't start \(name) "
                + "for your Focus."
        case .leftForSchedule:
            return "Your Focus ended while a sleep schedule on the pump runs, so faBolus left \(name) on for it. "
                + "If it's still on once the schedule ends, stop it on the Pump tab."
        case .stopOverdue(let why):
            let minutes = Int(ControlIQFocusPlanner.stopNoticeAfter / 60)
            let ended = "Your Focus ended \(minutes) minutes ago, and faBolus hasn't been able to stop \(name) yet."
            guard let why else { return ended + " It keeps trying. Check the Pump tab." }
            return ended + " It will once \(condition(why))."
        case .turnedOffMeanwhile(let outcome):
            let doing = report.on ? "starting" : "stopping"
            let sent = "Focus and Shortcuts was turned off while faBolus was \(doing) \(name) for your Focus. "
            switch (outcome, report.on) {
            case (.accepted, true):
                return sent + "The pump took it, and faBolus won't stop it. Stop it on the Pump tab if you want it off."
            case (.accepted, false): return sent + "The pump took it."
            case (.unconfirmed, true):
                return sent + "The pump didn't answer, so it may be on. faBolus won't stop it. Check the Pump tab."
            case (.unconfirmed, false):
                return sent + "The pump didn't answer, so it may still be on. Check the Pump tab."
            case (.refused, _), (.notSent, _): return sent + "The pump didn't take it."
            }
        case .bothAsked:
            return "Your Focus has both Control-IQ Sleep and Control-IQ Exercise turned on. The pump runs one at a "
                + "time, so faBolus started neither. Turn one off in the Focus's faBolus filter."
        }
    }

    /// The notice the OS holds for a stop still waiting, shown when it falls overdue unless faBolus withdraws it
    /// first. faBolus may have been closed since it last looked, so it claims only what was last known.
    public static func scheduledStopTitle(_ activity: ControlIQSwitch) -> String {
        "\(filterSwitch(activity)) may still be on"
    }

    public static func scheduledStopBody(_ activity: ControlIQSwitch) -> String {
        let name = ControlIQActivityCopy.name(activity)
        let minutes = Int(ControlIQFocusPlanner.stopNoticeAfter / 60)
        return "Your Focus ended \(minutes) minutes ago, and faBolus hadn't stopped \(name) when it last checked. "
            + "This may not be up to date, as faBolus may have been closed. Open faBolus to check whether \(name) "
            + "stopped."
    }

    /// What has to change before the wish can go.
    static func condition(_ waiting: ControlIQFocusPlanner.Waiting) -> String {
        switch waiting {
        case .notConnected: return "the pump connects"
        case .closed(.notRead): return "the pump has reported Control-IQ and the CGM session"
        case .closed(.controlIQOff): return "Control-IQ is on"
        case .closed(.noCGMSession): return "a CGM session is running"
        case .closed(.malfunction): return "the pump no longer reports a malfunction"
        case .notAllowed: return "the phone is no longer view only"
        case .focusUnknown: return "iOS says which Focus is on"
        case .bolus: return "the bolus is done"
        case .busy: return "the last change is settled"
        }
    }

    /// The Actions tab's line for an activity: what faBolus means to do for the Focus, or that it started it.
    public static func status(pending: Bool?, startedByFocus: Bool) -> String? {
        switch pending {
        case true?: return "Waiting to start for your Focus"
        case false?: return "Waiting to stop as your Focus ended"
        case nil: return startedByFocus ? "Started for your Focus" : nil
        }
    }
}
