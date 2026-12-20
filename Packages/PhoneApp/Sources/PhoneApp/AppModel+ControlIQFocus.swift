import Alerts
import Foundation
import faBolusCore

// MARK: - Exercise and Sleep following a Focus

extension AppModel {
    static let controlIQFocusPlannerKey = "controlIQ.focusPlanner"

    static func loadControlIQFocusPlanner(_ defaults: UserDefaults) -> ControlIQFocusPlanner {
        let saved = defaults.data(forKey: controlIQFocusPlannerKey).flatMap {
            try? JSONDecoder().decode(ControlIQFocusPlanner.self, from: $0)
        }
        return (saved ?? ControlIQFocusPlanner()).relaunched()
    }

    /// What the Focus filter asks of Control-IQ now.
    var controlIQFocusAsks: ControlIQFocusPlanner.Asks {
        let focus = NightFocus.saved(environment.settingsDefaults)
        return ControlIQFocusPlanner.Asks(sleep: focus.controlIQSleep, exercise: focus.controlIQExercise)
    }

    /// The app's state as the planner needs it: the Actions switch's checks, in the order it makes them.
    var controlIQFocusConditions: ControlIQFocusPlanner.Conditions {
        let waiting: ControlIQFocusPlanner.Waiting?
        if pump.link != .connected {
            waiting = .notConnected
        } else if let closed = controlIQActivitiesClosed {
            waiting = .closed(closed)
        } else if !AccessPolicy.evaluate(.setControlIQActivity, surface: .phoneUI, context: access).allowed {
            waiting = .notAllowed
        } else {
            waiting = nil
        }
        let slots = sleepScheduleSlots ?? []
        let scheduleOn = slots.contains { $0.enabled && $0.days & SleepSchedules.everyDay != 0 }
        // By the pump's own clock, read recently; unknown counts as not running, and the stop goes as before.
        let scheduleRunsNow =
            pumpDisplay(now: now).pumpMinuteOfWeek.map { SleepSchedules.runs(slots, atMinuteOfWeek: $0) } ?? false
        return ControlIQFocusPlanner.Conditions(
            offered: offersControlIQActivities, enabled: settings.controlIQFollowsFocus,
            // Only a recent report settles a wish: one from before a long drop, or from before a relaunch, says
            // nothing about what the pump runs now.
            activity: freshControlIQ?.activity, readAt: freshControlIQ == nil ? nil : pump.controlIQ?.receivedAt,
            waiting: waiting,
            focusReadAt: focusFilterReadAt, scheduleOn: scheduleOn, scheduleRunsNow: scheduleRunsNow)
    }

    /// The activity the Focus filter asks for now, if any, for the Actions tab. Read when the planner changes, which
    /// a filter change always reaches.
    public var controlIQFocusAsksFor: ControlIQSwitch? {
        _ = controlIQFocusPlanner
        return ControlIQSwitch.allCases.first { controlIQFocusAsks.asks($0) }
    }

    /// The Focus filter asks for both, which faBolus refuses, for the Actions tab.
    public var controlIQFocusAsksBoth: Bool {
        _ = controlIQFocusPlanner
        return controlIQFocusAsks.both
    }

    /// The Actions tab's line for `activity`: what faBolus is doing for the Focus, or nil.
    public func controlIQFocusStatus(_ activity: ControlIQSwitch) -> String? {
        ControlIQFocusCopy.status(
            pending: controlIQFocusPlanner.pending(activity),
            startedByFocus: controlIQFocusPlanner.startedByFocus(activity))
    }

    /// Another pump, or none: what faBolus started or meant to send was on the last one, never this.
    func forgetControlIQFocusPump() {
        apply(ControlIQFocusPlanner.Step(), controlIQFocusPlanner.forgettingThePump())
    }

    /// The Focus filter, the pump or the settings changed: Exercise and Sleep follow the Focus. Called after every
    /// pump event, so a wish waiting for the pump goes as soon as the checks pass.
    func controlIQFocusChanged() {
        guard launched else { return }
        var planner = controlIQFocusPlanner
        let step = planner.update(asks: controlIQFocusAsks, conditions: controlIQFocusConditions, now: now)
        apply(step, planner)
    }

    /// Saves the planner, tells each report, and makes the write it asks for through the Actions switch's path.
    private func apply(_ step: ControlIQFocusPlanner.Step, _ planner: ControlIQFocusPlanner) {
        if planner != controlIQFocusPlanner {
            controlIQFocusPlanner = planner
            if let data = try? JSONEncoder().encode(planner) {
                environment.settingsDefaults.set(data, forKey: Self.controlIQFocusPlannerKey)
            }
        }
        for report in step.reports { tell(report) }
        // After the reports, in the same order to the alerts: an overdue notice told now replaces its scheduled one.
        holdOverdueStopNotices()
        scheduleOverdueStopCheck()
        if step.needsFocusRead { askForTheFocus() }
        guard let send = step.send else { return }
        // The planner holds every other write back until this one's answer is in. The write asks again when its
        // turn comes: a Focus that ended, or came back on, while it waited behind other jobs no longer wants it.
        let stillWanted: @Sendable () async -> Bool = { @MainActor [weak self] in
            self?.controlIQFocusPlanner.pending(send.activity) == send.on
        }
        Task { [weak self] in
            guard let self else { return }
            let change = await self.sendControlIQActivity(send.activity, on: send.on, stillWanted: stillWanted)
            var planner = self.controlIQFocusPlanner
            let next = planner.sent(send, change: change, conditions: self.controlIQFocusConditions, now: self.now)
            self.apply(next, planner)
        }
    }

    /// Looks again when a waiting stop falls overdue, on the app's clock: with the pump out of reach, no pump event
    /// may come to tell the user.
    private func scheduleOverdueStopCheck() {
        let due = controlIQFocusPlanner.stopOverdueAt
        guard due != controlIQFocusOverdueCheckAt else { return }
        controlIQFocusOverdueCheck?.cancel()
        controlIQFocusOverdueCheck = nil
        controlIQFocusOverdueCheckAt = due
        guard let due else { return }
        let wait = environment.wait
        let seconds = max(0, due.timeIntervalSince(now))
        controlIQFocusOverdueCheck = Task { [weak self] in
            await wait(seconds)
            guard !Task.isCancelled, let self else { return }
            // Cleared first, so a check that ran a moment early is scheduled again.
            self.controlIQFocusOverdueCheckAt = nil
            self.controlIQFocusChanged()
        }
    }

    /// Has the OS hold a notice for each stop still waiting, for when it falls overdue: iOS may have faBolus
    /// suspended by then, and the check above with it. Withdrawn once the stop is no longer waiting untold.
    private func holdOverdueStopNotices() {
        let notices = ControlIQSwitch.allCases.compactMap { activity -> ScheduledNotice? in
            guard let due = controlIQFocusPlanner.stopFallsOverdueAt(activity) else { return nil }
            return ScheduledNotice(
                identifier: Self.overdueStopIdentifier(activity),
                title: ControlIQFocusCopy.scheduledStopTitle(activity),
                body: ControlIQFocusCopy.scheduledStopBody(activity), fireDate: due)
        }
        guard notices != controlIQFocusHeldNotices else { return }
        controlIQFocusHeldNotices = notices
        toAlerts.send { [alerts] in await alerts.controlIQFocusScheduledChanged(notices) }
    }

    /// The overdue notice's identifier, the scheduled one's and the app's own alike, so the app's replaces it.
    static func overdueStopIdentifier(_ activity: ControlIQSwitch) -> String {
        "controlIQFocus-\(activity.rawValue)-overdue"
    }

    /// Asks iOS again which Focus is on, at most once a minute, for a start that waits only for that.
    private func askForTheFocus() {
        guard readFocusFilter != nil else { return }
        if let last = focusFilterAskedAt, now.timeIntervalSince(last) < 60 { return }
        focusFilterAskedAt = now
        Task { [weak self] in await self?.rereadFocusFilter() }
    }

    /// Reads the Focus filter iOS has applied now (`readFocusFilter`, which saves it and posts `NightFocus.read`),
    /// at launch, on becoming active, and when a start waits for it.
    public func rereadFocusFilter() async {
        guard let readFocusFilter else { return }
        focusFilterAskedAt = now
        if await readFocusFilter() {
            focusFilterUnansweredTold = false
            return
        }
        // No answer: a Focus that ended while no process ran is unseen, so what faBolus started may run on, and a
        // start waits. Said once until iOS answers again; the next read (opening faBolus) tries again.
        guard !focusFilterUnansweredTold else { return }
        let reports = controlIQFocusPlanner.unanswered()
        guard !reports.isEmpty else { return }
        focusFilterUnansweredTold = true
        for report in reports { tell(report) }
    }

    /// A logbook entry, and for a failure a notice too, replacing the last one for the same activity. What went
    /// as asked posts nothing: the Actions tab and the logbook show it.
    private func tell(_ report: ControlIQFocusPlanner.Report) {
        let title = ControlIQFocusCopy.title(report)
        let body = ControlIQFocusCopy.body(report)
        let at = now
        if report.isFailure {
            let identifier: String
            switch report.kind {
            case .bothAsked: identifier = "controlIQFocus-both"
            case .stopOverdue: identifier = Self.overdueStopIdentifier(report.activity)
            default: identifier = "controlIQFocus-\(report.activity.rawValue)"
            }
            toAlerts.send { [alerts] in
                await alerts.controlIQFocusNotice(identifier: identifier, title: title, body: body)
            }
        }
        Task { [weak self, session] in
            await session.logFocusActivity(title: title, detail: body, at: at)
            self?.logbook = await session.historyEvents
        }
    }

    /// The alert switches settings shows: the Control-IQ Focus notice only for a pump whose activities follow one.
    public var alertSwitches: [NotificationBroker.Category] {
        switchableAlertCategories.filter { $0 != .controlIQFocus || offersControlIQActivities }
    }
}
