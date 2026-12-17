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

// MARK: - Exercise, Sleep and the sleep schedules

extension AppModel {
    private var pumpMalfunctioning: Bool { (pump.alerts?.value ?? []).contains(where: \.isMalfunction) }

    /// Exercise and Sleep are switched from the phone: a pump managed that way. Never a t:slim.
    public var offersControlIQActivities: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.controlIQActivity)
    }

    /// The sleep schedules are changed from the phone: a pump managed that way. Never a t:slim, whose
    /// schedules stay a read-only row.
    public var offersSleepSchedules: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.sleepSchedule)
    }

    /// Why Exercise and Sleep can't be switched now, as Tandem's Mobi app closes its switches; nil when they can.
    public var controlIQActivitiesClosed: ControlIQActivities.Closed? {
        ControlIQActivities.closed(
            controlIQ: pump.controlIQ?.value, cgmSessionActive: pump.cgmSessionActive?.value,
            malfunction: pumpMalfunctioning)
    }

    /// Exercise and Sleep may be switched: offered, connected, and open.
    public var canSwitchControlIQActivity: Bool {
        offersControlIQActivities && pump.link == .connected && controlIQActivitiesClosed == nil
    }

    /// A switch shows on only while it could be used and the pump reports its activity, as Tandem's app shows it.
    public func controlIQSwitchIsOn(_ activity: ControlIQSwitch) -> Bool {
        controlIQActivitiesClosed == nil && pump.controlIQ?.value.activity == activity.activity
    }

    /// Starts or stops Exercise or Sleep. What it says comes from the pump's read straight after the write.
    public func setControlIQActivity(_ activity: ControlIQSwitch, on: Bool) async -> ControlIQActivityResult {
        let before = pump.controlIQ?.value.activity
        let change = await sendControlIQActivity(activity, on: on)
        let reached = change.after.map { ($0.activity == activity.activity) == on } ?? false
        return ControlIQActivityResult(
            succeeded: change.outcome == .accepted && reached,
            message: ControlIQActivityCopy.result(activity, on: on, change: change, before: before))
    }

    /// The one path to the pump for Exercise and Sleep, the Actions switches' and a Focus's alike: open, through
    /// the policy, then the session's write and its read after.
    func sendControlIQActivity(_ activity: ControlIQSwitch, on: Bool) async -> ControlIQActivityChange {
        guard canSwitchControlIQActivity,
            AccessPolicy.evaluate(.setControlIQActivity, surface: .phoneUI, context: access).allowed
        else { return ControlIQActivityChange(outcome: .notSent) }
        return await session.setControlIQActivity(activity, on: on)
    }

    /// Why the sleep schedules can't be changed now, as Tandem's Mobi app closes its card; nil when they can.
    public var sleepSchedulesClosed: ControlIQActivities.Closed? {
        ControlIQActivities.schedulesClosed(controlIQ: pump.controlIQ?.value, malfunction: pumpMalfunctioning)
    }

    /// The Sleep Schedules entry may be opened: offered, connected, open, and both slots read.
    public var canOpenSleepSchedules: Bool {
        offersSleepSchedules && pump.link == .connected && sleepSchedulesClosed == nil && sleepScheduleSlots != nil
    }

    /// The two slots Tandem's Mobi app offers, as the pump last reported them.
    public var sleepScheduleSlots: [ControlIQSleepSchedule]? {
        guard let read = pump.sleepSchedules?.value, read.count > SleepSchedules.slots.upperBound else { return nil }
        return Array(read[SleepSchedules.slots])
    }

    /// The Actions entry's line: each slot that is on, "Off" with none, or that Control-IQ is off. Unknown until
    /// both are read, never "Off".
    public var sleepSchedulesSummary: String {
        guard let controlIQ = pump.controlIQ?.value else { return PumpDisplay.unknown }
        guard controlIQ.isEnabled else { return SleepScheduleCopy.controlIQOff }
        guard let slots = sleepScheduleSlots else { return PumpDisplay.unknown }
        let on = slots.enumerated()
            .filter { $0.element.enabled && $0.element.days & SleepSchedules.everyDay != 0 }
        guard !on.isEmpty else { return SleepScheduleCopy.off }
        return on.map { "\(SleepScheduleCopy.slot($0.offset)) \(SleepScheduleCopy.on.lowercased())" }
            .joined(separator: "\n")
    }

    /// Why `edit` can't be saved into `slot`, checked against the other slot as last read; nil when it can.
    public func sleepScheduleProblem(slot: Int, _ edit: ControlIQSleepSchedule) -> SleepSchedules.Problem? {
        guard let slots = sleepScheduleSlots, SleepSchedules.slots.contains(slot) else { return nil }
        return SleepSchedules.problem(edit, other: slots[1 - slot])
    }

    /// Saves one slot. What it says comes from the pump's read of the schedules straight after the write.
    public func saveSleepSchedule(slot: Int, _ edit: ControlIQSleepSchedule) async -> ControlIQActivityResult {
        guard canOpenSleepSchedules, let slots = sleepScheduleSlots, SleepSchedules.slots.contains(slot),
            SleepSchedules.canSave(edit, read: slots[slot]), sleepScheduleProblem(slot: slot, edit) == nil,
            AccessPolicy.evaluate(.editSleepSchedule, surface: .phoneUI, context: access).allowed
        else {
            let save = SleepScheduleSave(outcome: .notSent)
            return ControlIQActivityResult(
                succeeded: false, message: SleepScheduleCopy.result(slot: slot, asked: edit, save: save))
        }
        let save = await session.setSleepSchedule(slot: slot, to: edit)
        let reached = save.after.map { SleepSchedules.same($0, edit) } ?? false
        return ControlIQActivityResult(
            succeeded: save.outcome == .accepted && reached,
            message: SleepScheduleCopy.result(slot: slot, asked: edit, save: save),
            wasSent: save.outcome == .accepted || save.outcome == .unconfirmed)
    }
}
