import Foundation
import faBolusCore

// MARK: - Exercise and Sleep from a Shortcut

/// An Exercise or Sleep a Shortcut started, and when the pump's answer came: a report after that showing another
/// activity ends it.
public struct ControlIQShortcutStart: Codable, Sendable, Hashable {
    public let activity: ControlIQActivity
    public let at: Date
    /// The last report that still showed it.
    public var seenAt: Date?

    public init(activity: ControlIQActivity, at: Date, seenAt: Date? = nil) {
        self.activity = activity
        self.at = at
        self.seenAt = seenAt
    }
}

extension AppModel {
    static let controlIQShortcutStartKey = "controlIQ.shortcutStarted"

    static func loadControlIQShortcutStart(_ defaults: UserDefaults) -> ControlIQShortcutStart? {
        defaults.data(forKey: controlIQShortcutStartKey).flatMap {
            try? JSONDecoder().decode(ControlIQShortcutStart.self, from: $0)
        }
    }

    func setControlIQShortcutStarted(_ start: ControlIQShortcutStart?) {
        guard start != controlIQShortcutStarted else { return }
        let shownBefore = controlIQShortcutStarted?.activity
        controlIQShortcutStarted = start
        let defaults = environment.settingsDefaults
        if let start, let data = try? JSONEncoder().encode(start) {
            defaults.set(data, forKey: Self.controlIQShortcutStartKey)
        } else {
            defaults.removeObject(forKey: Self.controlIQShortcutStartKey)
        }
        // A later report of the same one changes nothing shown.
        if start?.activity != shownBefore { publishSurfaces() }
    }

    /// How long the pump may go unread with what a Shortcut started still counted as its own: with the phone away it
    /// may have ended, and a sleep schedule started the next, unseen. Control-IQ is read every 10 minutes while
    /// connected.
    static let controlIQShortcutUnseen: TimeInterval = 60 * 60

    /// What a Shortcut started ends once a report after its answer shows another activity, or comes after so long with
    /// none (`controlIQShortcutUnseen`) that it may be another start of the same one, or when the user turns Focus and
    /// Shortcuts off, as what a Focus started stops counting as faBolus's then. Called after every pump event and
    /// settings change.
    func settleControlIQShortcutStart() {
        guard var start = controlIQShortcutStarted else { return }
        guard settings.controlIQFollowsFocus else { return setControlIQShortcutStarted(nil) }
        let seen = start.seenAt ?? start.at
        guard let report = pump.controlIQ, report.receivedAt > seen else { return }
        guard report.value.activity == start.activity,
            report.receivedAt.timeIntervalSince(seen) <= Self.controlIQShortcutUnseen
        else { return setControlIQShortcutStarted(nil) }
        start.seenAt = report.receivedAt
        setControlIQShortcutStarted(start)
    }

    /// How long a run may wait for the pump: a run that launched faBolus, or one while the link is coming back. iOS
    /// ends a run after about 30 s, so this leaves time to send and read back.
    public static let controlIQShortcutWait: TimeInterval = 20

    /// How long after a run begins its write may still go: past this it is not sent, whatever held it (the wait, the
    /// pump's clock read, other requests ahead of it). An ask sent late, after a workout ended say, would be wrong.
    public static let controlIQShortcutSendBy: TimeInterval = 60

    /// A Shortcuts action should wait a little before judging: faBolus has just started, or the link is on its way
    /// back, or is up and the reads the run asks for are still coming, or another run, a tap's or a Focus's write is
    /// out and its answer and the read after it will say whether anything is left to do. A pump out of reach is not
    /// waited for: the action gives up at once and says so. A run waits no longer than `controlIQShortcutWait`.
    public var controlIQShortcutWaits: Bool {
        // Off in faBolus: the run says so at once, whatever the pump.
        guard settings.controlIQFollowsFocus else { return false }
        if controlIQShortcutRunning || controlIQFocusPlanner.isSending { return true }
        if controlIQWrite != nil, !controlIQWriteSettled { return true }
        let ready = offersControlIQActivities && pump.link == .connected && controlIQActivitiesClosed != .notRead
        if ready { return false }
        if isAwaitingFirstPumpRead { return true }
        return offersControlIQActivities && [.connecting, .authenticating, .connected].contains(pump.link)
    }

    /// Starts or stops Exercise or Sleep for a Shortcuts action: the Actions switch's checks, its policy and its
    /// write, once, or nothing. What it says comes from the pump's read straight after the write. Every run on a
    /// pump that offers the activities is a logbook entry, since an automation runs unseen, and a notice too when
    /// it failed.
    ///
    /// A run that is cancelled (the user stops the shortcut, or iOS ends it at its time limit) sends nothing from
    /// then on: Shortcuts has already said it failed, so a change reaching the pump afterwards would be unseen.
    /// Either posts the notice: both reach the run as the same task cancellation, and a run iOS ended went unseen.
    public func runControlIQShortcut(
        _ activity: ControlIQSwitch, on: Bool, origin: ControlIQShortcutCopy.Origin = .shortcut
    ) async -> ControlIQActivityResult {
        await runControlIQShortcut(activity, on: on, origin: origin, sleep: Self.controlIQShortcutPause)
    }

    /// A function, not a closure as `sleep`'s default argument: built with Xcode 26.6 (Swift 6.3.3), a run that waited
    /// with that default aborted the app ("freed pointer was not the last allocation").
    static func controlIQShortcutPause(_ duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }

    /// `runControlIQShortcut(_:on:)`, with `sleep` waiting between looks at the pump; tests pass one that moves
    /// their clock.
    func runControlIQShortcut(
        _ activity: ControlIQSwitch, on: Bool, origin: ControlIQShortcutCopy.Origin = .shortcut,
        sleep: (Duration) async throws -> Void
    ) async -> ControlIQActivityResult {
        let startedAt = now
        var cancelled = false
        // The wait comes first: a run that launched faBolus can start before the pairing is even loaded, and the
        // wait for the pump's first reads is there for it (`controlIQShortcutWaits`).
        var asked = false
        do {
            while controlIQShortcutWaits, now.timeIntervalSince(startedAt) < Self.controlIQShortcutWait {
                // Once a connection: the timed reads come too late for a run (`readForControlIQActivity`).
                if pump.link != .connected {
                    asked = false
                } else if !asked, offersControlIQActivities, controlIQActivitiesClosed == .notRead {
                    asked = true
                    Task { [session] in if await !session.readForControlIQActivity() { asked = false } }
                }
                try await sleep(.seconds(1))
            }
            try Task.checkCancellation()
        } catch {
            cancelled = true
        }
        guard offersControlIQActivities else {
            let message = pairing == nil ? ControlIQShortcutCopy.noPump : ControlIQShortcutCopy.notOffered
            return ControlIQActivityResult(succeeded: false, message: message)
        }
        // Runs go one at a time, each deciding from what the last left: two at once would both find the activity
        // not yet on and send it twice.
        let busy =
            controlIQShortcutRunning || controlIQFocusPlanner.isSending
            || (controlIQWrite != nil && !controlIQWriteSettled)
        if !busy { controlIQShortcutRunning = true }
        defer { if !busy { controlIQShortcutRunning = false } }
        // What ran before, from the read the run makes: the last timed one may be from before a schedule changed it.
        var before: ControlIQActivity?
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
            (outcome, before) = await sendControlIQShortcut(activity, on: on, startedAt: startedAt)
        }
        tellControlIQActivity(
            identifier: "controlIQFocus-\(activity.rawValue)",
            title: ControlIQShortcutCopy.title(activity, on: on, outcome: outcome),
            body: ControlIQShortcutCopy.body(activity, on: on, outcome: outcome, before: before, origin: origin),
            notice: outcome.isFailure)
        return ControlIQActivityResult(
            succeeded: outcome.succeeded,
            message: ControlIQShortcutCopy.message(activity, on: on, outcome: outcome, before: before))
    }

    /// A run past its checks: decides from a read of Control-IQ made now, not the last timed one, which may be
    /// minutes old with a sleep schedule having started or ended Sleep since. Without that read nothing is sent:
    /// whether the pump takes a second "on" for an activity already on is unverified. Returns what that read showed
    /// beside the outcome, for the words.
    private func sendControlIQShortcut(
        _ activity: ControlIQSwitch, on: Bool, startedAt: Date
    ) async -> (outcome: ControlIQShortcut.Outcome, before: ControlIQActivity?) {
        guard let read = await session.readControlIQ() else {
            return (.notSent(Task.isCancelled ? .cancelled : .notRead), nil)
        }
        let outcome = await sendControlIQShortcut(activity, on: on, startedAt: startedAt, over: read)
        return (outcome, read.activity)
    }

    private func sendControlIQShortcut(
        _ activity: ControlIQSwitch, on: Bool, startedAt: Date, over read: ControlIQStatus
    ) async -> ControlIQShortcut.Outcome {
        if Task.isCancelled { return .notSent(.cancelled) }
        if !read.isEnabled { return .notSent(.closed(.controlIQOff)) }
        if ControlIQShortcut.already(activity, on: on, reported: read.activity) { return .already }
        if now.timeIntervalSince(startedAt) > Self.controlIQShortcutSendBy { return .notSent(.late) }
        // Asked again when the write's turn comes, after the pump's clock is read and whatever else was ahead of it: a
        // run cancelled or too old by then sends nothing.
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
        // Held back here or by the session: a bolus that began, a Focus's write out, or a switch that closed. Nothing
        // reached the pump, so it is never said as the pump not starting or stopping it.
        if change.outcome == .notSent { return .notSent(controlIQShortcutHeldBack) }
        let outcome = ControlIQShortcut.outcome(activity, on: on, change: change)
        if case .done = outcome {
            if on {
                setControlIQShortcutStarted(ControlIQShortcutStart(activity: activity.activity, at: now))
            } else if controlIQShortcutStarted?.activity == activity.activity {
                setControlIQShortcutStarted(nil)
            }
        }
        return outcome
    }

    /// Why a run's write was held back after its checks had passed: what has changed since.
    private var controlIQShortcutHeldBack: ControlIQShortcut.NotSent {
        let allowed = AccessPolicy.evaluate(.setControlIQActivity, surface: .phoneUI, context: access).allowed
        if let why = ControlIQShortcut.notSent(
            enabled: settings.controlIQFollowsFocus, connected: pump.link == .connected,
            closed: controlIQActivitiesClosed, allowed: allowed)
        {
            return why
        }
        if bolusHoldsTempBasal { return .bolus }
        return controlIQFocusPlanner.isSending || !controlIQWriteSettled ? .busy : .heldBack
    }
}
