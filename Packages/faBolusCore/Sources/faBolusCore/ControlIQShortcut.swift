import Foundation

/// Control-IQ's Exercise and Sleep started and stopped by a Shortcuts action (Siri, or an automation such as an Apple
/// Watch workout starting) on a pump whose activities are switched from the phone. A run is one write through the
/// Actions switch's path and checks (`AppModel.setControlIQActivity`) or none, and always ends in a logbook entry and a
/// spoken answer: an automation runs out of sight, so it must say what it did. Only a run that didn't do what it asked
/// posts a notice too, so a daily automation that finds nothing to do stays quiet.
///
/// The rules:
/// - Nothing is sent until the user turns on the Focus and Shortcuts switch in faBolus's Actions tab, the same
///   switch a Focus needs: off by default, so no automation the user made elsewhere changes the pump before they
///   choose it in faBolus.
/// - Nothing is sent unless the Actions switch could send it now: connected, open, and the phone not read-only.
///   A run doesn't wait for a check to pass or keep a wish for later, as a Focus does: a Shortcut is a single
///   ask, and an ask sent late (after a workout ended, say) would be wrong.
/// - An activity the pump reports as asked, in a read made just before the write, gets no write: whether the pump
///   takes a second "on" for an activity already on is unverified, and the answer is the same either way. With no
///   such read nothing is sent.
/// - What a run says comes from the pump's read straight after the write, as the switch's words do.
/// - A run is the user's own ask, like a tap: a Focus ending later doesn't stop what a Shortcut started. Whichever
///   of a Focus, a schedule, a Shortcut or a tap acts last wins on the pump, and each says so.
public enum ControlIQShortcut {
    /// Why a run sends nothing.
    public enum NotSent: Sendable, Hashable {
        /// The Focus and Shortcuts switch is off in faBolus.
        case automationOff
        case notConnected
        /// The Actions switches are closed for this reason.
        case closed(ControlIQActivities.Closed)
        /// The access policy refused it: the phone is read-only.
        case notAllowed
        /// The run was cancelled before anything went: the user stopped it, or iOS ended it.
        case cancelled
        /// The run waited so long for the pump that its write would have gone late.
        case late
        /// A bolus is going or being prepared, which a write would wait behind.
        case bolus
        /// Another change to Exercise or Sleep was still out when the wait ended, or took this one's turn.
        case busy
        /// The pump didn't answer the read of Control-IQ made just before the write.
        case notRead
        /// It was held back when its turn came, for no reason the app can still see: the pump was busy or out of
        /// reach for a moment.
        case heldBack
    }

    /// How a run ended.
    public enum Outcome: Sendable, Hashable {
        /// The pump's read after the write shows what was asked.
        case done(ControlIQActivityChange)
        /// The pump already reported what was asked: nothing was sent.
        case already
        case notSent(NotSent)
        /// Sent, and the pump refused it, didn't answer, or its read after differs from what was asked.
        case notDone(ControlIQActivityChange)

        /// Whether the pump is now as asked, by its reports.
        public var succeeded: Bool {
            switch self {
            case .done, .already: return true
            case .notSent, .notDone: return false
            }
        }

        /// What was asked didn't happen, or may not have: the only outcomes that post a notice. Nothing sent counts,
        /// since the user's automation expected a change.
        public var isFailure: Bool { !succeeded }
    }

    /// Why a run can't send now, in the order the Actions switch checks; nil when it can.
    public static func notSent(
        enabled: Bool, connected: Bool, closed: ControlIQActivities.Closed?, allowed: Bool
    ) -> NotSent? {
        if !enabled { return .automationOff }
        if !connected { return .notConnected }
        if let closed { return .closed(closed) }
        if !allowed { return .notAllowed }
        return nil
    }

    /// Whether the pump's last report already shows `activity` as asked.
    public static func already(_ activity: ControlIQSwitch, on: Bool, reported: ControlIQActivity?) -> Bool {
        guard let reported else { return false }
        return (reported == activity.activity) == on
    }

    /// The outcome of a write that went: done only when the pump took it and its read after shows what was asked.
    public static func outcome(_ activity: ControlIQSwitch, on: Bool, change: ControlIQActivityChange) -> Outcome {
        let reached = change.after.map { ($0.activity == activity.activity) == on } ?? false
        return change.outcome == .accepted && reached ? .done(change) : .notDone(change)
    }
}

/// faBolus's words for Exercise and Sleep from a Shortcut: the action's spoken answer, its notice and logbook entry.
public enum ControlIQShortcutCopy {
    /// A pump with its own screen, where Exercise and Sleep are set on the pump.
    public static let notOffered =
        "faBolus starts Exercise and Sleep only on a pump with no screen of its own. Nothing was sent."
    /// No pump paired, or the pairing not loaded yet.
    public static let noPump = "faBolus has no pump paired to start Exercise and Sleep on. Nothing was sent."

    public static func title(_ activity: ControlIQSwitch, on: Bool, outcome: ControlIQShortcut.Outcome) -> String {
        let name = ControlIQFocusCopy.filterSwitch(activity)
        switch outcome {
        case .done: return on ? "\(name) on" : "\(name) off"
        case .already: return on ? "\(name) already on" : "\(name) already off"
        case .notDone(let change) where change.outcome == .unconfirmed: return "\(name) not confirmed"
        case .notSent, .notDone: return on ? "\(name) not started" : "\(name) not stopped"
        }
    }

    /// The action's answer. `before` is the activity the pump reported before the write.
    public static func message(
        _ activity: ControlIQSwitch, on: Bool, outcome: ControlIQShortcut.Outcome, before: ControlIQActivity?
    ) -> String {
        let name = ControlIQActivityCopy.name(activity)
        switch outcome {
        case .done(let change), .notDone(let change):
            return ControlIQActivityCopy.result(activity, on: on, change: change, before: before)
        case .already:
            return on
                ? "The pump already reports \(name) on, so nothing was sent."
                : "The pump doesn't report \(name) on, so there was nothing to stop."
        case .notSent(let why):
            return "Nothing was sent: \(reason(why))."
        }
    }

    /// Where a run came from, as the logbook says it.
    public enum Origin: Sendable { case shortcut, control }

    /// The notice's and the logbook's text: the answer, marked with its origin so it isn't taken for a Focus's.
    public static func body(
        _ activity: ControlIQSwitch, on: Bool, outcome: ControlIQShortcut.Outcome, before: ControlIQActivity?,
        origin: Origin = .shortcut
    ) -> String {
        (origin == .control ? "From a control. " : "From a Shortcut. ")
            + message(activity, on: on, outcome: outcome, before: before)
    }

    static func reason(_ why: ControlIQShortcut.NotSent) -> String {
        switch why {
        case .automationOff: return "“Start Exercise or Sleep” is off in faBolus’s Settings › Focus & Shortcuts"
        case .notConnected: return "faBolus isn't connected to the pump"
        case .closed(.notRead): return "the pump hasn't reported Control-IQ and the CGM session yet"
        case .closed(.controlIQOff): return "Control-IQ is off"
        case .closed(.noCGMSession): return "no CGM session is running"
        case .closed(.malfunction): return "the pump reports a malfunction"
        case .notAllowed: return "faBolus is view only on this phone"
        case .cancelled: return "the run was stopped before it could send"
        case .notRead: return "the pump didn't answer a read of Control-IQ, so faBolus couldn't tell what runs"
        case .bolus: return "a bolus is going or being prepared"
        case .busy: return "another change to Exercise or Sleep hadn't been settled by the pump yet"
        case .late: return "the pump wasn't ready within a minute of the run, and a later change could come too late"
        case .heldBack: return "the pump was busy or out of reach when it was due to go"
        }
    }
}
