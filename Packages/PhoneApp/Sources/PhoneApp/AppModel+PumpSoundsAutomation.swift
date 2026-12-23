import Alerts
import Foundation
import faBolusCore

/// What a Shortcuts action that sets the pump's sounds answers.
public struct PumpSoundsShortcutResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
}

// MARK: - The pump's sounds from a Focus or a Shortcut

extension AppModel {
    static let pumpSoundsFocusPlannerKey = "pumpSounds.focusPlanner"

    static func loadPumpSoundsFocusPlanner(_ defaults: UserDefaults) -> PumpSoundsFocusPlanner {
        let saved = defaults.data(forKey: pumpSoundsFocusPlannerKey).flatMap {
            try? JSONDecoder().decode(PumpSoundsFocusPlanner.self, from: $0)
        }
        return (saved ?? PumpSoundsFocusPlanner()).relaunched()
    }

    /// Keeps the planner and saves it at once: what the pump's sounds were before a Focus must be saved before a
    /// write can change them.
    private func setPumpSoundsFocusPlanner(_ planner: PumpSoundsFocusPlanner) {
        guard planner != pumpSoundsFocusPlanner else { return }
        pumpSoundsFocusPlanner = planner
        if let data = try? JSONEncoder().encode(planner) {
            environment.settingsDefaults.set(data, forKey: Self.pumpSoundsFocusPlannerKey)
        }
    }

    /// Why a write of the sounds couldn't go now, or nil when it could.
    private var pumpSoundsWaiting: PumpSoundsFocusPlanner.Waiting? {
        if pump.link != .connected { return .notConnected }
        if !AccessPolicy.evaluate(.editPumpAlerts, surface: .phoneUI, context: access).allowed { return .notAllowed }
        return bolusHoldsTempBasal ? .bolus : nil
    }

    /// The sounds screen's line on what a Focus has changed or still has to, or nil.
    public var pumpSoundsFocusStatus: String? {
        PumpSoundsAutomationCopy.status(
            pending: pumpSoundsFocusPlanner.isPending, holdsChanges: pumpSoundsFocusPlanner.holdsChanges)
    }

    /// The Focus filter, the pump or the settings changed: the pump's sounds follow the Focus. Called after every
    /// pump event, so a change waiting for the pump goes as soon as it can.
    func pumpSoundsFocusChanged() {
        // A Shortcut decides from the pump's sounds as they are: a Focus's write waits for it, and is asked for
        // again when it ends.
        guard launched, !pumpSoundsShortcutRunning else { return }
        var planner = pumpSoundsFocusPlanner
        let waiting = pumpSoundsWaiting
        let step = planner.update(
            asks: pumpSoundTestAsk ?? NightFocus.saved(environment.settingsDefaults).pumpSounds,
            conditions: PumpSoundsFocusPlanner.Conditions(
                offered: offersPumpSounds, enabled: pumpSoundTestAsk != nil || settings.pumpSoundsFollowFocus,
                waiting: waiting, focusReadAt: pumpSoundTestAsk != nil ? now : focusFilterReadAt), now: now)
        let overdue = planner.tellOverdue(waiting: waiting, now: now)
        setPumpSoundsFocusPlanner(planner)
        if let overdue { tell(overdue) }
        followOverduePumpSounds()
        switch step {
        case .nothing: break
        case .readFocus: askForTheFocus()
        case .send(let send): Task { [weak self] in await self?.sendPumpSounds(send) }
        }
    }

    private func sendPumpSounds(_ send: PumpSoundsFocusPlanner.Send) async {
        let willSend: @Sendable (PumpSoundsSetting) async -> Bool = { @MainActor [weak self] read in
            guard let self, self.pumpSoundsWaiting == nil else { return false }
            var planner = self.pumpSoundsFocusPlanner
            let wanted = planner.willSend(send, over: read)
            self.setPumpSoundsFocusPlanner(planner)
            return wanted
        }
        let result = await session.setPumpSounds(choose: { send.target(from: $0) }, stillWanted: willSend)
        if pumpSoundTestAsk != nil { pumpSoundTestOutcome = result.outcome }
        var planner = pumpSoundsFocusPlanner
        let report = planner.sent(send, result: result, now: now)
        setPumpSoundsFocusPlanner(planner)
        if let report { tell(report) }
        forgetSettledSoundTest()
        // The Focus may have changed while it was out. After the report: putting back given up has its notice posted
        // before the overdue one is withdrawn.
        pumpSoundsFocusChanged()
    }

    func tell(_ report: PumpSoundsFocusPlanner.Report) {
        let source = pumpSoundsSource
        // A test says on its own screen how its set went; only sounds it leaves on the pump are told.
        if source == .test {
            switch report {
            case .set, .putBack, .notSet: return
            case .notPutBack, .putBackOverdue, .leftOnPump, .focusUnanswered: break
            }
        }
        tellPumpSounds(
            title: PumpSoundsAutomationCopy.title(report, for: source),
            body: PumpSoundsAutomationCopy.body(report, for: source), notice: report.isFailure)
    }

    static let pumpSoundsTestedKey = "pumpSounds.tested"

    /// Once nothing a test set is left on the pump, its own sounds or a Focus's back in place, what comes next is a
    /// Focus's.
    func forgetSettledSoundTest() {
        guard pumpSoundTestAsk == nil, !pumpSoundsFocusPlanner.isPending,
            !pumpSoundsFocusPlanner.holdsChanges || focusAsksForPumpSounds
        else { return }
        environment.settingsDefaults.removeObject(forKey: Self.pumpSoundsTestedKey)
    }

    /// What set the sounds the pump may still hold: saved, as a test's are put back after a relaunch too.
    var pumpSoundsSource: PumpSoundsAutomationCopy.Source {
        guard environment.settingsDefaults.bool(forKey: Self.pumpSoundsTestedKey) else { return .focus }
        return pumpSoundTestAsk != nil || !focusAsksForPumpSounds ? .test : .focus
    }

    private var focusAsksForPumpSounds: Bool {
        settings.pumpSoundsFollowFocus && !NightFocus.saved(environment.settingsDefaults).pumpSounds.isEmpty
    }

    // MARK: Putting back that is overdue

    /// Its own, apart from a failure's: it is withdrawn once the sounds no longer wait.
    static let overduePumpSoundsIdentifier = "pumpSoundsFocus-overdue"

    /// The notice held while the pump's sounds wait to go back: the OS's for its time, then faBolus's own once told,
    /// under one identifier so it replaces the other.
    var overduePumpSoundsNotice: ScheduledNotice? {
        switch pumpSoundsFocusPlanner.overdueNotice {
        case nil:
            // While a test's sounds are on the pump, in case faBolus is closed before it can put them back.
            guard pumpSoundTestAsk != nil, pumpSoundsFocusPlanner.holdsChanges, let began = pumpSoundTestStartedAt
            else { return nil }
            return ScheduledNotice(
                identifier: Self.overduePumpSoundsIdentifier, title: PumpSoundsAutomationCopy.scheduledOverdueTitle,
                body: PumpSoundsAutomationCopy.scheduledOverdueBody(for: .test),
                fireDate: began.addingTimeInterval(ControlIQFocusPlanner.stopNoticeAfter))
        case .scheduled(let due)?:
            return ScheduledNotice(
                identifier: Self.overduePumpSoundsIdentifier, title: PumpSoundsAutomationCopy.scheduledOverdueTitle,
                body: PumpSoundsAutomationCopy.scheduledOverdueBody(for: pumpSoundsSource), fireDate: due)
        case .told(let why)?:
            let report = PumpSoundsFocusPlanner.Report.putBackOverdue(why)
            return ScheduledNotice(
                identifier: Self.overduePumpSoundsIdentifier,
                title: PumpSoundsAutomationCopy.title(report, for: pumpSoundsSource),
                body: PumpSoundsAutomationCopy.body(report, for: pumpSoundsSource), fireDate: nil)
        }
    }

    /// Holds or withdraws that notice, and looks again when it is due to be told: with the pump out of reach, no
    /// pump event may come to tell the user.
    private func followOverduePumpSounds() {
        holdOverdueNotices()
        let due = pumpSoundsFocusPlanner.overdueCheckAt
        guard due != pumpSoundsOverdueCheckAt else { return }
        pumpSoundsOverdueCheck?.cancel()
        pumpSoundsOverdueCheck = nil
        pumpSoundsOverdueCheckAt = due
        guard let due else { return }
        let wait = environment.wait
        let seconds = max(0, due.timeIntervalSince(now))
        pumpSoundsOverdueCheck = Task { [weak self] in
            await wait(seconds)
            guard !Task.isCancelled, let self else { return }
            // Cleared only for a check that ran a moment early, so it is scheduled again; never for a time that has
            // passed, which could wake over and over.
            if self.now < due { self.pumpSoundsOverdueCheckAt = nil }
            self.pumpSoundsFocusChanged()
        }
    }

    /// One identifier for a Focus's and a Shortcut's, so the notice showing is the last failure.
    private func tellPumpSounds(title: String, body: String, notice: Bool) {
        tellControlIQActivity(identifier: "pumpSoundsFocus", title: title, body: body, notice: notice)
    }

    /// The user set these kinds on the sounds screen or with a Shortcut.
    func pumpSoundsChangedByUser(_ changed: PumpSoundsAsk) {
        var planner = pumpSoundsFocusPlanner
        planner.userChanged(changed)
        setPumpSoundsFocusPlanner(planner)
        followOverduePumpSounds()
    }

    /// Another pump, or none. Sounds a Focus left on the last one can't be put back from here, so that is said.
    func forgetPumpSoundsFocusPump() {
        if pumpSoundsFocusPlanner.holdsChanges { tell(.leftOnPump) }
        setPumpSoundsFocusPlanner(pumpSoundsFocusPlanner.forgettingThePump())
        followOverduePumpSounds()
    }

    // MARK: A Shortcut

    /// A run should wait a little before judging, as an Exercise or Sleep run does (`controlIQShortcutWaits`).
    private var pumpSoundsShortcutWaits: Bool {
        guard settings.pumpSoundsFollowFocus else { return false }
        if pumpSoundsShortcutRunning || pumpSoundsFocusPlanner.isSending { return true }
        if offersPumpSounds, pump.link == .connected { return false }
        if isAwaitingFirstPumpRead { return true }
        return offersPumpSounds && [.connecting, .authenticating].contains(pump.link)
    }

    /// Sets the kinds of sound `ask` names for a Shortcuts action, once or not at all, and leaves the rest. Nothing is
    /// kept to send later, and a run cancelled or a minute old by the time its write would go sends nothing. Each
    /// run on a pump that offers it is a logbook entry, a failed one a notice too: an automation runs unseen.
    public func runPumpSoundsShortcut(_ ask: PumpSoundsAsk) async -> PumpSoundsShortcutResult {
        await runPumpSoundsShortcut(ask, sleep: Self.controlIQShortcutPause)
    }

    /// `runPumpSoundsShortcut(_:)`, with `sleep` waiting between looks at the pump; tests pass one that moves their
    /// clock.
    func runPumpSoundsShortcut(
        _ ask: PumpSoundsAsk, sleep: (Duration) async throws -> Void
    ) async -> PumpSoundsShortcutResult {
        guard !ask.isEmpty else {
            return PumpSoundsShortcutResult(succeeded: false, message: PumpSoundsAutomationCopy.nothingAsked)
        }
        let startedAt = now
        do {
            while now.timeIntervalSince(startedAt) < Self.controlIQShortcutWait {
                if !pumpSoundsShortcutWaits {
                    // The link shows as connected a moment before the session knows the pump on it, and until then
                    // the session sends nothing.
                    guard settings.pumpSoundsFollowFocus, offersPumpSounds, pump.link == .connected else { break }
                    if await session.knowsConnectedPump { break }
                }
                try await sleep(.seconds(1))
            }
        } catch {
            // Cancelled: `Task.isCancelled` says so below.
        }
        guard offersPumpSounds else {
            return PumpSoundsShortcutResult(
                succeeded: false,
                message: pairing == nil ? PumpSoundsAutomationCopy.noPump : PumpSoundsAutomationCopy.notOffered)
        }
        let result = await sendPumpSoundsShortcut(ask, startedAt: startedAt)
        tellPumpSounds(
            title: PumpSoundsAutomationCopy.shortcutTitle(succeeded: result.succeeded),
            body: "From a Shortcut. " + result.message, notice: !result.succeeded)
        return result
    }

    private func sendPumpSoundsShortcut(_ ask: PumpSoundsAsk, startedAt: Date) async -> PumpSoundsShortcutResult {
        func refused(_ message: String) -> PumpSoundsShortcutResult {
            PumpSoundsShortcutResult(succeeded: false, message: message)
        }
        if Task.isCancelled { return refused(PumpSoundsAutomationCopy.cancelled) }
        guard settings.pumpSoundsFollowFocus else { return refused(PumpSoundsAutomationCopy.off) }
        guard pump.link == .connected else { return refused(PumpSoundsAutomationCopy.notConnected) }
        guard AccessPolicy.evaluate(.editPumpAlerts, surface: .phoneUI, context: access).allowed else {
            return refused(PumpSoundsAutomationCopy.notAllowed)
        }
        guard pumpSoundsWaiting == nil, !pumpSoundsShortcutRunning, !pumpSoundsFocusPlanner.isSending else {
            return refused(PumpSoundsAutomationCopy.answer(.notSent, ask: ask))
        }
        pumpSoundsShortcutRunning = true
        defer {
            pumpSoundsShortcutRunning = false
            pumpSoundsFocusChanged()
        }
        let sendBy = startedAt.addingTimeInterval(Self.controlIQShortcutSendBy)
        let stillWanted: @Sendable (PumpSoundsSetting) async -> Bool = { @MainActor [weak self] _ in
            guard let self, !Task.isCancelled else { return false }
            return self.now <= sendBy && self.pumpSoundsWaiting == nil
        }
        let outcome = await session.setPumpSounds(choose: { ask.applied(to: $0) }, stillWanted: stillWanted).outcome
        // The user's own from here, whatever a Focus set: also when the pump already had it so.
        if [.done, .unchanged, .unconfirmed].contains(outcome) { pumpSoundsChangedByUser(ask) }
        if outcome == .notSent, Task.isCancelled { return refused(PumpSoundsAutomationCopy.cancelled) }
        return PumpSoundsShortcutResult(
            succeeded: outcome == .done || outcome == .unchanged,
            message: PumpSoundsAutomationCopy.answer(outcome, ask: ask))
    }
}
