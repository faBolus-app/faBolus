import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// Starts or stops Exercise or Sleep (SetModes, op 204), as Tandem's Mobi app's Actions switches do, only
    /// while the session's own reads say the switch is open (Control-IQ on, a CGM session running, no
    /// malfunction). Then Control-IQ is read again at once, and its answer comes back with the outcome: what the
    /// pump reports on is what the screen says, not what was asked (whether starting one ends the other is
    /// unverified). Tandem's app reads nothing after it and waits for the pump's notice.
    public func setControlIQActivity(_ activity: ControlIQSwitch, on: Bool) async -> ControlIQActivityChange {
        guard connectionCapabilities?.managementActions.contains(.controlIQActivity) == true, state.link.isConnected,
            ControlIQActivities.closed(
                controlIQ: state.controlIQ?.value, cgmSessionActive: state.cgmSessionActive?.value,
                malfunction: (state.alerts?.value ?? []).contains(where: \.isMalfunction)) == nil
        else { return ControlIQActivityChange(outcome: .notSent) }
        let mode: SetModesRequest.ModeCommand =
            switch (activity, on) {
            case (.sleep, true): .sleepModeOn
            case (.sleep, false): .sleepModeOff
            case (.exercise, true): .exerciseModeOn
            case (.exercise, false): .exerciseModeOff
            }
        let outcome = await signedWrite(SetModesRequest(mode: mode)) { ($0 as? SetModesResponse)?.status }
        return ControlIQActivityChange(outcome: outcome, after: await readControlIQAfterWrite())
    }

    /// Saves one of the two sleep schedules (SetSleepSchedule, op 206), as Tandem's Mobi app's schedule screen
    /// does: the fields that differ from the slot last read are marked changed, and nothing goes without a read
    /// of both slots to check it against, a change, Control-IQ on and no malfunction. Its reply has only a status.
    /// Then the schedules are read again at once and the slot's answer comes back with the outcome, and
    /// Control-IQ is read too, as Tandem's app does once the pump's notice comes.
    public func setSleepSchedule(slot: Int, to edit: ControlIQSleepSchedule) async -> SleepScheduleSave {
        guard connectionCapabilities?.managementActions.contains(.sleepSchedule) == true, state.link.isConnected,
            SleepSchedules.slots.contains(slot), let read = state.sleepSchedules?.value, read.count > 1,
            ControlIQActivities.schedulesClosed(
                controlIQ: state.controlIQ?.value,
                malfunction: (state.alerts?.value ?? []).contains(where: \.isMalfunction)) == nil,
            SleepSchedules.canSave(edit, read: read[slot]),
            SleepSchedules.problem(edit, other: read[1 - slot]) == nil
        else { return SleepScheduleSave(outcome: .notSent) }
        let changes = SleepSchedules.changes(from: read[slot], to: edit)
        var mask: SetSleepScheduleRequest.ChangeMask = []
        if changes.contains(.enabled) { mask.insert(.enabled) }
        if changes.contains(.days) { mask.insert(.activeDays) }
        if changes.contains(.start) { mask.insert(.startTime) }
        if changes.contains(.end) { mask.insert(.endTime) }
        guard
            let request = SetSleepScheduleRequest(
                slot: slot, enabled: edit.enabled, activeDays: edit.days, startMinutes: edit.startMinutes,
                endMinutes: edit.endMinutes, changes: mask)
        else { return SleepScheduleSave(outcome: .notSent) }
        let outcome = await signedWrite(request) { ($0 as? SetSleepScheduleResponse)?.status }
        if !isQueued(ControlIQInfoV2Request.self) { enqueue([ControlIQInfoV2Request()], priority: .status) }
        return SleepScheduleSave(outcome: outcome, after: await readSleepSchedulesAfterWrite()?[slot])
    }

    /// Control-IQ read straight after a write, waited on; nil when it doesn't come back whole. The reply also
    /// updates the session's state, as any read's does.
    private func readControlIQAfterWrite() async -> ControlIQStatus? {
        guard case .reply(let reply) = await exchange(ControlIQInfoV2Request(), priority: .user),
            let info = reply.message as? ControlIQInfoV2Response,
            info.cargo.count >= ControlIQInfoV2Response.props.size
        else { return nil }
        return ControlIQStatus(
            isEnabled: info.closedLoopEnabled, activity: ControlIQActivity(rawMode: info.currentUserModeType))
    }

    /// The sleep schedules read straight after a write, waited on; nil when they don't come back whole.
    private func readSleepSchedulesAfterWrite() async -> [ControlIQSleepSchedule]? {
        guard case .reply(let reply) = await exchange(ControlIQSleepScheduleRequest(), priority: .user),
            let read = reply.message as? ControlIQSleepScheduleResponse, read.schedules.count == 4
        else { return nil }
        return read.schedules.map {
            ControlIQSleepSchedule(
                enabled: $0.enabled, days: $0.activeDays, startMinutes: $0.startTime, endMinutes: $0.endTime)
        }
    }
}

// MARK: - Following a Focus

extension PumpSession {
    /// The logbook entries of what faBolus did for a Focus take ids from here up: below the clock changes'
    /// (`clockChangeEventBase`), and like them far above any pump history sequence number.
    static let focusEntryEventBase: UInt32 = 0xE000_0000

    /// Puts what faBolus did with Exercise or Sleep for a Focus or a Shortcut in the logbook, kept with the pump's
    /// own records. The pump's history has its own record of the change; this one says what asked for it, and also
    /// records what was waited for, refused or not sent.
    public func logFocusActivity(title: String, detail: String, at date: Date) async {
        record.focusEntries &+= 1
        saveRecord()
        let event = HistoryEvent(
            id: Self.focusEntryEventBase &+ (record.focusEntries % Self.focusEntryIdSpan), date: date, category: .mode,
            title: title, detail: detail)
        var batch = PumpHistoryBatch()
        batch.events = [event]
        if let historySink {
            do { try await historySink.record(batch) } catch {
                sessionLog.error(
                    "Focus entry not saved to the logbook: \(String(describing: error), privacy: .public)")
            }
        }
        addEvents([event])
    }

    /// The ids stay below the clock changes' however many entries are made; the oldest would long have left the
    /// logbook before one is reused.
    static let focusEntryIdSpan: UInt32 = clockChangeEventBase - focusEntryEventBase
}
