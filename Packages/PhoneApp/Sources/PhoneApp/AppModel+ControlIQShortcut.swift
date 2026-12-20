import Foundation
import faBolusCore

// MARK: - Exercise and Sleep from a Shortcut

extension AppModel {
    /// How long a run may wait for the pump: a run that launched faBolus, or one while the link is coming back.
    public static let controlIQShortcutWait: TimeInterval = 20

    /// A Shortcuts action should wait a little before judging: faBolus has just started and the pump's first reads
    /// may still be coming, or the link is on its way back. A pump out of reach is not waited for: the action
    /// gives up at once and says so. A run waits no longer than `controlIQShortcutWait`.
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
    ///
    /// A run that is cancelled (the user stops the shortcut, or iOS ends it at its time limit) sends nothing from
    /// then on: Shortcuts has already said it failed, so a change reaching the pump afterwards would be unseen.
    /// `sleep` waits between looks at the pump; tests pass one that moves their clock.
    public func runControlIQShortcut(
        _ activity: ControlIQSwitch, on: Bool,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> ControlIQActivityResult {
        guard offersControlIQActivities else {
            return ControlIQActivityResult(succeeded: false, message: ControlIQShortcutCopy.notOffered)
        }
        let startedAt = now
        var cancelled = false
        do {
            while controlIQShortcutWaits, now.timeIntervalSince(startedAt) < Self.controlIQShortcutWait {
                try await sleep(.seconds(1))
            }
            try Task.checkCancellation()
        } catch {
            cancelled = true
        }
        let before = pump.controlIQ?.value.activity
        let outcome: ControlIQShortcut.Outcome
        let allowed = AccessPolicy.evaluate(.setControlIQActivity, surface: .phoneUI, context: access).allowed
        if cancelled {
            outcome = .notSent(.cancelled)
        } else if let why = ControlIQShortcut.notSent(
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
            // Asked again just before the write goes, after the pump's clock is read: a run cancelled meanwhile
            // sends nothing.
            let change = await sendControlIQActivity(activity, on: on, stillWanted: { !Task.isCancelled })
            outcome =
                change.outcome == .notSent && Task.isCancelled
                ? .notSent(.cancelled) : ControlIQShortcut.outcome(activity, on: on, change: change)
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
