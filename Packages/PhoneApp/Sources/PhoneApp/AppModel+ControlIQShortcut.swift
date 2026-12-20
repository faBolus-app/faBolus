import Foundation
import faBolusCore

// MARK: - Exercise and Sleep from a Shortcut

extension AppModel {
    /// How long a run may wait for the pump: a run that launched faBolus, or one while the link is coming back.
    public static let controlIQShortcutWait: TimeInterval = 20

    /// How long after a run begins its write may still go: past this it is not sent, whatever held it (the wait,
    /// the pump's clock read, the session's queue). An ask sent late, after a workout ended say, would be wrong.
    /// The write itself then waits at most `PumpSession`'s management-write limit for its turn.
    public static let controlIQShortcutSendBy: TimeInterval = 60

    /// A Shortcuts action should wait a little before judging: faBolus has just started and the pump's first reads
    /// may still be coming, or the link is on its way back, or another run, a tap's or a Focus's write is out and
    /// its answer and the read after it will say whether anything is left to do. A pump out of reach is not
    /// waited for: the action gives up at once and says so. A run waits no longer than `controlIQShortcutWait`.
    public var controlIQShortcutWaits: Bool {
        // Off in faBolus: the run says so at once, whatever the pump.
        guard settings.controlIQFollowsFocus else { return false }
        if controlIQShortcutRunning || controlIQFocusPlanner.isSending { return true }
        if controlIQWrite != nil, !controlIQWriteSettled { return true }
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
            let message = pairing == nil ? ControlIQShortcutCopy.noPump : ControlIQShortcutCopy.notOffered
            return ControlIQActivityResult(succeeded: false, message: message)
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
        // Runs go one at a time, each deciding from what the last left: two at once would both find the activity
        // not yet on and send it twice.
        let busy =
            controlIQShortcutRunning || controlIQFocusPlanner.isSending
            || (controlIQWrite != nil && !controlIQWriteSettled)
        if !busy { controlIQShortcutRunning = true }
        defer { if !busy { controlIQShortcutRunning = false } }
        let before = pump.controlIQ?.value.activity
        let outcome: ControlIQShortcut.Outcome
        let allowed = AccessPolicy.evaluate(.setControlIQActivity, surface: .phoneUI, context: access).allowed
        if cancelled {
            outcome = .notSent(.cancelled)
        } else if let why = ControlIQShortcut.notSent(
            enabled: settings.controlIQFollowsFocus, connected: pump.link == .connected,
            closed: controlIQActivitiesClosed, allowed: allowed)
        {
            outcome = .notSent(why)
        } else if bolusHoldsTempBasal {
            outcome = .notSent(.bolus)
        } else if busy {
            outcome = .notSent(.busy)
        } else {
            outcome = await sendControlIQShortcut(activity, on: on, startedAt: startedAt)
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

    /// A run past its checks: decides from a read of Control-IQ made now, not the last timed one, which may be
    /// minutes old with a sleep schedule having started or ended Sleep since. Without that read nothing is sent:
    /// whether the pump takes a second "on" for an activity already on is unverified.
    private func sendControlIQShortcut(
        _ activity: ControlIQSwitch, on: Bool, startedAt: Date
    ) async -> ControlIQShortcut.Outcome {
        let read = await session.readControlIQ()
        if Task.isCancelled { return .notSent(.cancelled) }
        guard let read else { return .notSent(.notRead) }
        if !read.isEnabled { return .notSent(.closed(.controlIQOff)) }
        if ControlIQShortcut.already(activity, on: on, reported: read.activity) { return .already }
        if now.timeIntervalSince(startedAt) > Self.controlIQShortcutSendBy { return .notSent(.late) }
        // Asked again just before the write goes, after the pump's clock is read: a run cancelled or too old by
        // then sends nothing.
        let sendBy = startedAt.addingTimeInterval(Self.controlIQShortcutSendBy)
        let stillWanted: @Sendable () async -> Bool = { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return false }
            return self.now <= sendBy
        }
        let change = await sendControlIQActivity(activity, on: on, stillWanted: stillWanted)
        // A Focus's pending write or retry must not undo the user's change.
        if change.outcome == .accepted || change.outcome == .unconfirmed { controlIQChangedByUser(activity, on: on) }
        if change.outcome == .notSent, Task.isCancelled { return .notSent(.cancelled) }
        if change.outcome == .notSent, now > sendBy { return .notSent(.late) }
        return ControlIQShortcut.outcome(activity, on: on, change: change)
    }
}
