import Foundation
import faBolusCore

/// How an Exercise, Sleep or sleep schedule write went, in faBolus's words.
public struct ControlIQActivityResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
    /// The write went to the pump (taken or unanswered), so what the pump reports now counts, not what was asked.
    public let wasSent: Bool

    public init(succeeded: Bool, message: String, wasSent: Bool = false) {
        self.succeeded = succeeded
        self.message = message
        self.wasSent = wasSent || succeeded
    }
}

/// The last Exercise or Sleep switch the user pressed and how it went, for the Actions tab.
public struct ControlIQActivityPress: Sendable, Hashable {
    public let activity: ControlIQSwitch
    public let on: Bool
    public let result: ControlIQActivityResult

    public init(_ activity: ControlIQSwitch, on: Bool, result: ControlIQActivityResult) {
        self.activity = activity
        self.on = on
        self.result = result
    }
}

/// An Exercise, Sleep or sleep schedule write sent from the phone: what it changed, when it went, and once
/// answered, when, and when the session's read-back after it came in (nil when it didn't).
public struct ControlIQWrite: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case activity, schedule }
    public let kind: Kind
    public let sentAt: Date
    public var answeredAt: Date?
    public var readBackAt: Date?
    public var answered: Bool { answeredAt != nil }
}

// MARK: - Exercise, Sleep and the sleep schedules

extension AppModel {
    private var pumpMalfunctioning: Bool { (pump.alerts?.value ?? []).contains(where: \.isMalfunction) }

    /// Control-IQ only while read recently enough to show as current: the pump isn't asked again on a link drop,
    /// and a scheduled Sleep may have ended meanwhile. Older counts as not read, and shows only marked as old.
    var freshControlIQ: ControlIQStatus? {
        pump.controlIQ?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
    }

    /// Exercise and Sleep are switched from the phone: a pump managed that way. Never a t:slim.
    public var offersControlIQActivities: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.controlIQActivity)
    }

    /// The sleep schedules are changed from the phone: a pump managed that way. Never a t:slim, whose
    /// schedules stay a read-only row.
    public var offersSleepSchedules: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.sleepSchedule)
    }

    /// Why Exercise and Sleep can't be switched now, on recent reads; nil when they can.
    public var controlIQActivitiesClosed: ControlIQActivities.Closed? {
        ControlIQActivities.closed(
            controlIQ: freshControlIQ,
            cgmSessionActive: pump.cgmSessionActive?.valueIfFresh(
                within: freshness.settingsStatusStaleAfter, now: now),
            malfunction: pumpMalfunctioning)
    }

    /// The last write is answered and a read after it shows what the pump has: the session's own read-back once
    /// this copy of the state has caught up with it, or else a later read.
    public var controlIQWriteSettled: Bool {
        guard let write = controlIQWrite else { return true }
        guard let answeredAt = write.answeredAt else { return false }
        let read = write.kind == .activity ? pump.controlIQ?.receivedAt : pump.sleepSchedules?.receivedAt
        guard let read else { return false }
        // At or after the answer: the session sends one request at a time, so a read stamped then came in after it.
        return write.readBackAt.map { read >= $0 } ?? (read >= answeredAt)
    }

    /// Why no Exercise, Sleep or schedule write may go now though the pump's own rule allows it: the last one
    /// isn't settled, or a bolus is going or may be, which an untested write would wait behind for hours.
    public var controlIQWriteHeld: String? {
        if !controlIQWriteSettled { return ControlIQActivityCopy.waitingForPump }
        if bolusHoldsTempBasal { return ControlIQActivityCopy.bolusGoing }
        return nil
    }

    /// What the Actions tab says under the switches. A change that may not have happened comes first, until a read
    /// settles it: a switch closed meanwhile must not hide it. Then why they are closed, how the last press went (a
    /// success only while the pump still reports it: an Exercise that has ended since isn't "started"), and what
    /// holds the next.
    public func controlIQActivitiesNote(after press: ControlIQActivityPress?) -> String? {
        if let press, press.result.wasSent, !press.result.succeeded, !controlIQWriteSettled {
            return press.result.message
        }
        let connected = pump.link == .connected
        if connected, let closed = controlIQActivitiesClosed { return ControlIQActivityCopy.closed(closed) }
        if let press {
            let ended =
                press.result.succeeded && controlIQWriteSettled && controlIQSwitchIsOn(press.activity) != press.on
            if !ended { return press.result.message }
        }
        return connected ? controlIQWriteHeld : nil
    }

    /// Exercise and Sleep may be switched: offered, connected, open, and nothing holding the write.
    public var canSwitchControlIQActivity: Bool {
        offersControlIQActivities && pump.link == .connected && controlIQActivitiesClosed == nil
            && controlIQWriteHeld == nil
    }

    /// The activity the last Control-IQ read reported, when that read is too old to count as current; nil while
    /// it is recent or none came. Shown marked as old rather than as off: a scheduled Sleep may still run.
    public var oldControlIQActivity: ControlIQActivity? {
        guard freshControlIQ == nil else { return nil }
        return pump.controlIQ?.value.activity
    }

    /// The Exercise or Sleep running now by a recent read, whoever started it, for the dashboard's mark; nil
    /// otherwise, and always on a pump with its own screen. A stale read shows no mark.
    public var controlIQRunning: ControlIQActivity? {
        guard offersControlIQActivities, let running = freshControlIQ?.activity, running != .normal else { return nil }
        return running
    }

    /// The Exercise or Sleep running now, by a recent read, that a Focus or a Shortcut started through faBolus,
    /// for the wand on the dashboard's and the Live Activity's mark; nil otherwise, and always on a pump with its
    /// own screen.
    public var controlIQAutomated: ControlIQActivity? {
        guard let running = controlIQRunning else { return nil }
        if controlIQShortcutStarted?.activity == running { return running }
        let byFocus = ControlIQSwitch.allCases.contains {
            $0.activity == running && controlIQFocusPlanner.startedByFocus($0)
        }
        return byFocus ? running : nil
    }

    /// A switch shows on only while the pump's rule leaves it open and a recent read reports its activity. A switch
    /// held for a bolus or a write still shows the pump's report. With only an old read, it shows that read's
    /// activity, marked as old by the screen, and stays closed, but only where that read would have shown it on while
    /// recent (the same rule on its own values), so it never claims more than a current read showed.
    public func controlIQSwitchIsOn(_ activity: ControlIQSwitch) -> Bool {
        if let old = oldControlIQActivity {
            let wouldShow =
                ControlIQActivities.closed(
                    controlIQ: pump.controlIQ?.value, cgmSessionActive: pump.cgmSessionActive?.value,
                    malfunction: pumpMalfunctioning) == nil
            return wouldShow && old == activity.activity
        }
        return controlIQActivitiesClosed == nil && freshControlIQ?.activity == activity.activity
    }

    /// Starts or stops Exercise or Sleep. What it says comes from the pump's read straight after the write.
    public func setControlIQActivity(_ activity: ControlIQSwitch, on: Bool) async -> ControlIQActivityResult {
        let before = freshControlIQ?.activity
        guard canSwitchControlIQActivity,
            AccessPolicy.evaluate(.setControlIQActivity, surface: .phoneUI, context: access).allowed
        else {
            let change = ControlIQActivityChange(outcome: .notSent)
            return ControlIQActivityResult(
                succeeded: false,
                message: controlIQWriteHeld
                    ?? ControlIQActivityCopy.result(activity, on: on, change: change, before: before))
        }
        let change = await sendControlIQActivity(activity, on: on)
        // The session held it back (a bolus that began, another change out): say so, never "didn't start".
        if change.outcome == .notSent {
            return ControlIQActivityResult(
                succeeded: false, message: controlIQWriteHeld ?? ControlIQActivityCopy.notSentBusy)
        }
        let reached = change.after.map { ($0.activity == activity.activity) == on } ?? false
        return ControlIQActivityResult(
            succeeded: change.outcome == .accepted && reached,
            message: ControlIQActivityCopy.result(activity, on: on, change: change, before: before),
            wasSent: change.outcome == .accepted || change.outcome == .unconfirmed)
    }

    /// The one path to the pump for Exercise and Sleep, the Actions switches' and a Focus's alike: open, through
    /// the policy, then the session's write and its read after. The write holds the next one until it settles.
    /// `stillWanted` is asked just before the write goes (`PumpSession.setControlIQActivity`).
    func sendControlIQActivity(
        _ activity: ControlIQSwitch, on: Bool, stillWanted: (@Sendable () async -> Bool)? = nil
    ) async -> ControlIQActivityChange {
        guard canSwitchControlIQActivity,
            AccessPolicy.evaluate(.setControlIQActivity, surface: .phoneUI, context: access).allowed
        else { return ControlIQActivityChange(outcome: .notSent) }
        let sentAt = now
        controlIQWrite = ControlIQWrite(kind: .activity, sentAt: sentAt)
        let change = await session.setControlIQActivity(activity, on: on, stillWanted: stillWanted)
        await settleControlIQWrite(sentAt: sentAt, answeredAt: now, outcome: change.outcome)
        return change
    }

    /// Why the sleep schedules can't be changed now, on a recent read of Control-IQ; nil when they can.
    public var sleepSchedulesClosed: ControlIQActivities.Closed? {
        ControlIQActivities.schedulesClosed(controlIQ: freshControlIQ, malfunction: pumpMalfunctioning)
    }

    /// The Sleep Schedules entry may be opened: offered, connected, open, and both slots read.
    public var canOpenSleepSchedules: Bool {
        offersSleepSchedules && pump.link == .connected && sleepSchedulesClosed == nil && sleepScheduleSlots != nil
    }

    /// A schedule may be saved now: the entry is open and nothing holds the write.
    public var canSaveSleepSchedule: Bool { canOpenSleepSchedules && controlIQWriteHeld == nil }

    /// The two slots offered, as the pump last reported them.
    public var sleepScheduleSlots: [ControlIQSleepSchedule]? {
        guard let read = pump.sleepSchedules?.value, read.count > SleepSchedules.slots.upperBound else { return nil }
        return Array(read[SleepSchedules.slots])
    }

    /// The Actions entry's line: each slot that is on, "Off" with none, or that Control-IQ is off. Unknown until
    /// both are read, and while Control-IQ's read is old, never "Off".
    public var sleepSchedulesSummary: String {
        guard let controlIQ = freshControlIQ else { return PumpDisplay.unknown }
        guard controlIQ.isEnabled else { return SleepScheduleCopy.controlIQOff }
        guard let slots = sleepScheduleSlots else { return PumpDisplay.unknown }
        let on = slots.enumerated()
            .filter { $0.element.enabled && $0.element.days & SleepSchedules.everyDay != 0 }
        guard !on.isEmpty else { return SleepScheduleCopy.off }
        return on.map { "\(SleepScheduleCopy.slot($0.offset)) \(SleepScheduleCopy.on.lowercased())" }
            .joined(separator: "\n")
    }

    /// Reads the schedules again, when their screen opens: they are otherwise read hourly, and one changed elsewhere
    /// since would be checked, and saved over, from the old copy.
    public func refreshSleepSchedules() async {
        guard offersSleepSchedules else { return }
        await session.readSleepSchedules()
    }

    /// Why `edit` can't be saved into `slot`, checked against the other slot as last read; nil when it can.
    public func sleepScheduleProblem(slot: Int, _ edit: ControlIQSleepSchedule) -> SleepSchedules.Problem? {
        guard let slots = sleepScheduleSlots, SleepSchedules.slots.contains(slot) else { return nil }
        return SleepSchedules.problem(edit, other: slots[1 - slot])
    }

    /// Saves one slot. What it says comes from the pump's read of the schedules straight after the write.
    public func saveSleepSchedule(slot: Int, _ edit: ControlIQSleepSchedule) async -> ControlIQActivityResult {
        guard canSaveSleepSchedule, let slots = sleepScheduleSlots, SleepSchedules.slots.contains(slot),
            SleepSchedules.canSave(edit, read: slots[slot]), sleepScheduleProblem(slot: slot, edit) == nil,
            AccessPolicy.evaluate(.editSleepSchedule, surface: .phoneUI, context: access).allowed
        else {
            let save = SleepScheduleSave(outcome: .notSent)
            return ControlIQActivityResult(
                succeeded: false,
                message: (canOpenSleepSchedules ? controlIQWriteHeld : nil)
                    ?? SleepScheduleCopy.result(slot: slot, asked: edit, save: save))
        }
        let sentAt = now
        controlIQWrite = ControlIQWrite(kind: .schedule, sentAt: sentAt)
        let save = await session.setSleepSchedule(slot: slot, to: edit)
        await settleControlIQWrite(sentAt: sentAt, answeredAt: now, outcome: save.outcome)
        if save.outcome == .notSent {
            return ControlIQActivityResult(
                succeeded: false, message: controlIQWriteHeld ?? ControlIQActivityCopy.notSentBusy)
        }
        let reached = save.after.map { SleepSchedules.same($0, edit) } ?? false
        return ControlIQActivityResult(
            succeeded: save.outcome == .accepted && reached,
            message: SleepScheduleCopy.result(slot: slot, asked: edit, save: save),
            wasSent: save.outcome == .accepted || save.outcome == .unconfirmed)
    }

    /// A write that reached the pump, or may have, holds the next one until a read after it; one that surely
    /// didn't (refused, or never sent) holds nothing. `answeredAt` is taken as the session's call returns, before
    /// anything else is awaited: the read the session queues again when its read-back is lost can come in during
    /// the await here, and it must still count as after the answer.
    private func settleControlIQWrite(sentAt: Date, answeredAt: Date, outcome: PumpWriteOutcome) async {
        guard let kind = controlIQWrite?.kind else { return }
        let readBackAt: Date?
        switch kind {
        case .activity: readBackAt = await session.controlIQReadBackAt
        case .schedule: readBackAt = await session.sleepSchedulesReadBackAt
        }
        guard controlIQWrite?.sentAt == sentAt else { return }
        switch outcome {
        case .accepted, .unconfirmed:
            controlIQWrite?.answeredAt = answeredAt
            controlIQWrite?.readBackAt = readBackAt
        case .refused, .notSent: controlIQWrite = nil
        }
    }
}
