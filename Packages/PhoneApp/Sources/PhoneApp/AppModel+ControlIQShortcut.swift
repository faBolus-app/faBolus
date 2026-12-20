import Foundation
import faBolusCore

// MARK: - Exercise and Sleep from a Shortcut

extension AppModel {
    /// A Shortcuts action should wait a little before judging: faBolus has just started and the pump's first reads
    /// may still be coming, or the link is on its way back. A pump out of reach is not waited for: the action
    /// gives up at once and says so. The action bounds the wait itself.
    public var controlIQShortcutWaits: Bool {
        // Off in faBolus: the run says so at once, whatever the pump.
        guard settings.controlIQFollowsFocus else { return false }
        let ready = offersControlIQActivities && pump.link == .connected && controlIQActivitiesClosed != .notRead
        if ready { return false }
        if isAwaitingFirstPumpRead { return true }
        return offersControlIQActivities && [.connecting, .authenticating].contains(pump.link)
    }

    /// Starts or stops Exercise or Sleep for a Shortcuts action: the Actions switch's checks, its policy and its
    /// write, once, or nothing. What it says comes from the pump's read straight after the write. Every run on a
    /// pump that offers the activities is a logbook entry, since an automation runs unseen, and a notice too when
    /// it failed.
    public func runControlIQShortcut(_ activity: ControlIQSwitch, on: Bool) async -> ControlIQActivityResult {
        guard offersControlIQActivities else {
            return ControlIQActivityResult(succeeded: false, message: ControlIQShortcutCopy.notOffered)
        }
        let before = pump.controlIQ?.value.activity
        let outcome: ControlIQShortcut.Outcome
        let allowed = AccessPolicy.evaluate(.setControlIQActivity, surface: .phoneUI, context: access).allowed
        if let why = ControlIQShortcut.notSent(
            enabled: settings.controlIQFollowsFocus, connected: pump.link == .connected, closed: controlIQActivitiesClosed, allowed: allowed)
        {
            outcome = .notSent(why)
        } else if ControlIQShortcut.already(
            activity, on: on,
            // Only a recent report may stand in for a write: an old one may miss a schedule or the pump ending it.
            reported: pump.controlIQ?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)?.activity)
        {
            outcome = .already
        } else {
            let change = await sendControlIQActivity(activity, on: on)
            outcome = ControlIQShortcut.outcome(activity, on: on, change: change)
        }
        tellControlIQActivity(
            identifier: "controlIQFocus-\(activity.rawValue)",
            title: ControlIQShortcutCopy.title(activity, on: on, outcome: outcome),
            body: ControlIQShortcutCopy.body(activity, on: on, outcome: outcome, before: before),
            notice: outcome.isFailure)
        return ControlIQActivityResult(
            succeeded: outcome.succeeded,
            message: ControlIQShortcutCopy.message(activity, on: on, outcome: outcome, before: before))
    }
}
