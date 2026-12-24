import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// Exercise, Sleep or a sleep schedule may be written now: a pump managed that way, connected, no other such
    /// write out, and no bolus going or being prepared. An untested write waits while a bolus is followed (an
    /// extended bolus's later part included), so a press then would sit unanswered for hours and change how
    /// Control-IQ doses long after.
    func mayWriteControlIQ(_ action: PumpManagementAction) -> Bool {
        connectionCapabilities?.managementActions.contains(action) == true && state.link.isConnected
            && !writesUnderWay.contains(.controlIQ) && !bolusUnderway && preparingDose == 0
    }

    /// Control-IQ as last read, only while recent enough to show as current: the pump isn't asked again on a
    /// link drop, and a scheduled Sleep may have ended meanwhile.
    private var freshControlIQ: ControlIQStatus? {
        state.controlIQ?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: clock())
    }

    private var pumpMalfunctioning: Bool { (state.alerts?.value ?? []).contains(where: \.isMalfunction) }

    /// Starts or stops Exercise or Sleep (SetModes, op 204), only while the session's own recent reads say the
    /// switch is open (Control-IQ on, a CGM session running, no malfunction). Then Control-IQ is read again at
    /// once, and its answer comes back with the outcome: what the pump reports on is what the screen says, not
    /// what was asked (whether starting one ends the other is unverified). `stillWanted`, for a
    /// write made with no tap (a Focus's), is asked just before the write goes; false sends nothing.
    public func setControlIQActivity(
        _ activity: ControlIQSwitch, on: Bool, stillWanted: (@Sendable () async -> Bool)? = nil
    ) async -> ControlIQActivityChange {
        let window = freshness.settingsStatusStaleAfter
        guard mayWriteControlIQ(.controlIQActivity),
            ControlIQActivities.closed(
                controlIQ: freshControlIQ,
                cgmSessionActive: state.cgmSessionActive?.valueIfFresh(within: window, now: clock()),
                malfunction: pumpMalfunctioning) == nil
        else { return ControlIQActivityChange(outcome: .notSent) }
        writesUnderWay.insert(.controlIQ)
        defer { writesUnderWay.remove(.controlIQ) }
        controlIQReadBackAt = nil
        let mode: SetModesRequest.ModeCommand =
            switch (activity, on) {
            case (.sleep, true): .sleepModeOn
            case (.sleep, false): .sleepModeOff
            case (.exercise, true): .exerciseModeOn
            case (.exercise, false): .exerciseModeOff
            }
        let outcome = await signedWrite(
            SetModesRequest(mode: mode), status: { ($0 as? SetModesResponse)?.status }, stillWanted: stillWanted)
        guard outcome != .notSent else { return ControlIQActivityChange(outcome: .notSent) }
        let after = await readControlIQAfterWrite()
        if after == nil { readAgain(ControlIQInfoV2Request()) }
        return ControlIQActivityChange(outcome: outcome, after: after)
    }

    /// Saves one of the two sleep schedules (SetSleepSchedule, op 206): the fields that differ from the slot last
    /// read are marked changed, and nothing goes without a read of both slots to check it against, a change,
    /// Control-IQ on and no malfunction. Its reply has only a status. Then the schedules are read again at once
    /// and the slot's answer comes back with the outcome, and Control-IQ is read too.
    public func setSleepSchedule(slot: Int, to edit: ControlIQSleepSchedule) async -> SleepScheduleSave {
        guard mayWriteControlIQ(.sleepSchedule),
            SleepSchedules.slots.contains(slot), let read = state.sleepSchedules?.value, read.count > 1,
            ControlIQActivities.schedulesClosed(controlIQ: freshControlIQ, malfunction: pumpMalfunctioning) == nil,
            SleepSchedules.canSave(edit, read: read[slot]),
            SleepSchedules.problem(edit, other: read[1 - slot]) == nil
        else { return SleepScheduleSave(outcome: .notSent) }
        guard
            let request = built(
                Self.sleepScheduleRequest(slot: slot, from: read[slot], to: edit), "SetSleepScheduleRequest")
        else { return SleepScheduleSave(outcome: .notSent) }
        writesUnderWay.insert(.controlIQ)
        defer { writesUnderWay.remove(.controlIQ) }
        sleepSchedulesReadBackAt = nil
        let outcome = await signedWrite(request) { ($0 as? SetSleepScheduleResponse)?.status }
        guard outcome != .notSent else { return SleepScheduleSave(outcome: .notSent) }
        readAgain(ControlIQInfoV2Request())
        let after = await readSleepSchedulesAfterWrite()
        if after == nil { readAgain(ControlIQSleepScheduleRequest()) }
        return SleepScheduleSave(outcome: outcome, after: after?[slot])
    }

    /// The schedule write for `edit` over the slot as last read, marking what differs; nil when TandemKit won't build it.
    static func sleepScheduleRequest(
        slot: Int, from read: ControlIQSleepSchedule, to edit: ControlIQSleepSchedule
    ) -> SetSleepScheduleRequest? {
        let changes = SleepSchedules.changes(from: read, to: edit)
        var mask: SetSleepScheduleRequest.ChangeMask = []
        if changes.contains(.enabled) { mask.insert(.enabled) }
        if changes.contains(.days) { mask.insert(.activeDays) }
        if changes.contains(.start) { mask.insert(.startTime) }
        if changes.contains(.end) { mask.insert(.endTime) }
        return SetSleepScheduleRequest(
            slot: slot, enabled: edit.enabled, activeDays: edit.days, startMinutes: edit.startMinutes,
            endMinutes: edit.endMinutes, changes: mask)
    }

    /// Queues a read nobody waits on, unless one is queued already: after a write whose own read-back was lost,
    /// so what the screen shows catches up with the pump without waiting for the timed reads (Control-IQ every
    /// 10 minutes, the schedules every hour).
    private func readAgain<Read: TandemMessages.Message>(_ read: Read) {
        if !isQueued(Read.self) { enqueue([read], priority: .status) }
    }

    /// Control-IQ read straight after a write, waited on; nil when it doesn't come back whole. The reply also
    /// updates the session's state, as any read's does.
    private func readControlIQAfterWrite() async -> ControlIQStatus? {
        guard let read = await readControlIQStatus() else { return nil }
        controlIQReadBackAt = state.controlIQ?.receivedAt
        return read
    }

    /// Control-IQ read now and waited on, for a write made with no tap that first asks whether anything is left
    /// to do (a Shortcut's): the last timed read may be minutes old, and a sleep schedule may have started or
    /// ended Sleep since. Nil when the pump isn't managed that way, isn't connected, or the read doesn't come
    /// back whole. It waits for its turn no longer than a management write does.
    public func readControlIQ() async -> ControlIQStatus? {
        guard connectionCapabilities?.managementActions.contains(.controlIQActivity) == true,
            state.link.isConnected
        else { return nil }
        return await readControlIQStatus()
    }

    /// The sleep schedules read now, for their screen opening. Nothing is read when the pump isn't managed that way or
    /// isn't connected, or while an Exercise, Sleep or schedule write is out, which reads them itself.
    public func readSleepSchedules() async {
        guard connectionCapabilities?.managementActions.contains(.sleepSchedule) == true, state.link.isConnected,
            !writesUnderWay.contains(.controlIQ)
        else { return }
        _ = await readBack(ControlIQSleepScheduleRequest())
    }

    /// Reads now, for a Shortcut's run on a connection that hasn't read them yet, what decides whether Exercise and
    /// Sleep may be switched. The timed reads wait for the connection to hold, 20 s on a Mobi, which is most of the
    /// time iOS gives the run; these go one after another, as the user's own action. The malfunctions go first, then
    /// every list, since a new malfunction stands only once each list is read after it (`pendingMalfunctions`), and
    /// Control-IQ last: once it shows as read, a malfunction shows too. One that doesn't come back ends it, and the
    /// timed reads bring the rest.
    ///
    /// - Returns: false when it asked for nothing, since the link shows as connected a moment before the pump on it is
    ///   known: ask again then.
    @discardableResult
    public func readForControlIQActivity() async -> Bool {
        guard state.link.isConnected, connectionCapabilities?.managementActions.contains(.controlIQActivity) == true
        else { return false }
        let lists = PumpAlertKind.allCases.map(Self.statusRead(for:))
        for read in [MalfunctionStatusRequest()] + lists + [CGMStatusRequest(), ControlIQInfoV2Request()] {
            guard state.link.isConnected, case .reply = await readBack(onThisPump(read, now: uptime())) else {
                return true
            }
        }
        return true
    }

    private func readControlIQStatus() async -> ControlIQStatus? {
        guard case .reply(let reply) = await readBack(ControlIQInfoV2Request()),
            let info = reply.message as? ControlIQInfoV2Response,
            info.cargo.count >= ControlIQInfoV2Response.props.size
        else { return nil }
        return ControlIQStatus(
            isEnabled: info.closedLoopEnabled, activity: ControlIQActivity(rawMode: info.currentUserModeType))
    }

    /// The sleep schedules read straight after a write, waited on; nil when they don't come back whole.
    private func readSleepSchedulesAfterWrite() async -> [ControlIQSleepSchedule]? {
        guard case .reply(let reply) = await readBack(ControlIQSleepScheduleRequest()),
            let read = reply.message as? ControlIQSleepScheduleResponse, read.schedules.count == 4
        else { return nil }
        sleepSchedulesReadBackAt = state.sleepSchedules?.receivedAt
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
