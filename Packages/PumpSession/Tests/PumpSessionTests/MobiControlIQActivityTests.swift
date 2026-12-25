import Foundation
import PumpScript
import TandemMessages
import Testing
import os

@testable import PumpSession
@testable import faBolusCore

/// Control-IQ's Exercise and Sleep and its sleep schedules, changed from the phone on a pump with no screen: the
/// pump's own answer decides how it went, and what comes back is the pump's next read. A t:slim is sent none.
@MainActor
@Suite struct MobiControlIQActivityTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                $0.controlIQEnabled = true
                configure($0)
            })
        await rig.startHeld()
        // Control-IQ, the CGM session and the schedules are read with the settings, after the essentials.
        await rig.run(for: 10)
        return rig
    }

    func set(_ rig: Rig, _ activity: ControlIQSwitch, on: Bool) async -> ControlIQActivityChange? {
        let session = rig.session
        return await rig.run(upTo: 30) { await session.setControlIQActivity(activity, on: on) }
    }

    func save(_ rig: Rig, slot: Int, _ edit: ControlIQSleepSchedule) async -> SleepScheduleSave? {
        let session = rig.session
        return await rig.run(upTo: 30) { await session.setSleepSchedule(slot: slot, to: edit) }
    }

    /// A Shortcut's reads go before the connection has held, Control-IQ last, after every list a new malfunction is
    /// judged with. With no pump known yet they aren't asked for, and the answer says so.
    @Test func aShortcutsReadsGoBeforeTheHoldWithControlIQLast() async {
        let first = await heldRig()
        #expect(await first.session.state.controlIQ != nil)
        // The same pump's reads are known to work by the record its first connection left.
        let rig = Rig(model: .mobi, record: first.store.load(), configure: { $0.controlIQEnabled = true })
        let session = rig.session
        #expect(await session.readForControlIQActivity() == false)
        await rig.start()
        await rig.untilConnected()
        let before = rig.pump.arrivals.count
        #expect(await rig.run(upTo: 5) { await session.readForControlIQActivity() } == true)
        let asked = rig.pump.arrivals[before...].map(\.opCode)
        #expect(asked.last == ControlIQInfoV2Request.props.opCode)
        #expect(asked.contains(MalfunctionStatusRequest.props.opCode))
        #expect(await session.state.controlIQ != nil)
    }

    /// The byte is 1 sleep on, 2 off, 3 exercise on, 4 off, and the read after it comes back.
    @Test func sleepStartsAndTheReadAfterSaysSo() async {
        let rig = await heldRig()
        let result = await set(rig, .sleep, on: true)
        #expect(result == ControlIQActivityChange(outcome: .accepted, after: .init(isEnabled: true, activity: .sleep)))
        #expect(rig.pump.arrivals(of: SetModesRequest.self).map { Array($0.cargo.prefix(1)) } == [[1]])
        #expect(await rig.session.state.controlIQ?.value.activity == .sleep)
    }

    @Test(arguments: [
        (ControlIQSwitch.sleep, true, 1), (.sleep, false, 2), (.exercise, true, 3), (.exercise, false, 4)
    ])
    func eachSwitchSendsItsCommand(_ activity: ControlIQSwitch, _ on: Bool, _ command: Int) async {
        let rig = await heldRig()
        _ = await set(rig, activity, on: on)
        #expect(rig.pump.modesSet == [command])
    }

    /// A write no longer wanted by the time its turn comes (a Focus that ended while it waited) isn't sent, and
    /// nothing is read back after it.
    @Test func aWriteNoLongerWantedIsntSent() async {
        let rig = await heldRig()
        let session = rig.session
        let result = await rig.run(upTo: 30) {
            await session.setControlIQActivity(.sleep, on: true, stillWanted: { false })
        }
        #expect(result == ControlIQActivityChange(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetModesRequest.self).isEmpty)
    }

    /// Starts a write that waits behind a slow routine read: the read is queued while the pump's clock is read for the
    /// write, so it takes the wire first. Returns once the read is out and the write waits its turn.
    func writeBehindASlowRead(
        _ rig: Rig, stillWanted: @escaping @Sendable () async -> Bool
    ) async -> Task<ControlIQActivityChange, Never> {
        let session = rig.session
        rig.pump.nextAnswers[MessageKey(TimeSinceResetRequest.self)] = [.late(seconds: 1)]
        rig.pump.nextAnswers[MessageKey(CurrentBatteryV2Request.self)] = [.late(seconds: 15)]
        let batteryReads = rig.pump.arrivals(of: CurrentBatteryV2Request.self).count
        let clockReads = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        let write = Task { await session.setControlIQActivity(.exercise, on: true, stillWanted: stillWanted) }
        await rig.run(for: 0.5)
        #expect(rig.pump.arrivals(of: TimeSinceResetRequest.self).count == clockReads + 1)
        await session.enqueue([CurrentBatteryV2Request()], priority: .status)
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: CurrentBatteryV2Request.self).count == batteryReads + 1)
        #expect(rig.pump.arrivals(of: SetModesRequest.self).isEmpty)
        return write
    }

    /// Whether it is still wanted is asked when its turn comes, not when it joins the queue.
    @Test(arguments: [true, false])
    func aWriteWaitingItsTurnIsAskedAgainThen(_ wanted: Bool) async {
        let rig = await heldRig()
        let answer = OSAllocatedUnfairLock(initialState: true)
        let write = await writeBehindASlowRead(rig) { answer.withLock { $0 } }
        answer.withLock { $0 = wanted }
        await rig.run(for: 20)
        #expect(await rig.value(of: write)?.outcome == (wanted ? .accepted : .notSent))
        #expect(rig.pump.modesSet == (wanted ? [3] : []))
    }

    /// The caller's cancellation while the write waits its turn reaches the check.
    @Test func aWriteCancelledWhileItWaitsIsntSent() async {
        let rig = await heldRig()
        let write = await writeBehindASlowRead(rig) { !Task.isCancelled }
        write.cancel()
        await rig.run(for: 20)
        #expect(await rig.value(of: write)?.outcome == .notSent)
        #expect(rig.pump.arrivals(of: SetModesRequest.self).isEmpty)
    }

    /// The queue goes on after a write it held back: the next one is sent.
    @Test func theQueueGoesOnAfterAWriteHeldBack() async {
        let rig = await heldRig()
        let write = await writeBehindASlowRead(rig) { false }
        await rig.run(for: 20)
        #expect(await rig.value(of: write)?.outcome == .notSent)
        #expect(await set(rig, .sleep, on: true)?.outcome == .accepted)
        #expect(rig.pump.modesSet == [1])
    }

    @Test func aRefusedStatusIsRefusedAndStillReadBack() async {
        let rig = await heldRig { $0.setModesStatus = 1 }
        let result = await set(rig, .exercise, on: true)
        #expect(result?.outcome == .refused)
        #expect(result?.after == ControlIQStatus(isEnabled: true, activity: .normal))
    }

    /// Nothing goes while the switch would be closed: Control-IQ off, no CGM session (one starting doesn't
    /// count), or a malfunction.
    @Test(arguments: [0, 1, 2])
    func aClosedSwitchSendsNothing(_ closed: Int) async {
        let rig = await heldRig {
            switch closed {
            case 0: $0.controlIQEnabled = false
            case 1: $0.cgmSessionState = 1
            default: $0.malfunctionBitmap = 1
            }
        }
        #expect(await set(rig, .sleep, on: true) == ControlIQActivityChange(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetModesRequest.self).isEmpty)
    }

    /// A save carries eight bytes: slot, on, days, start and end (u16), and the fields changed.
    @Test func aScheduleIsSavedWithItsChangesAndReadBack() async {
        // Slot 1 is turned off so the new nights don't overlap it.
        let rig = await heldRig { $0.sleepSchedules[0].enabled = false }
        // Slot 2 is off at midnight to midnight; turned on for weekdays 23:00 to 06:30.
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x1F, startMinutes: 23 * 60, endMinutes: 6 * 60 + 30)
        let wrote = await save(rig, slot: 1, edit)
        #expect(wrote == SleepScheduleSave(outcome: .accepted, after: edit))
        #expect(
            rig.pump.arrivals(of: SetSleepScheduleRequest.self).map { Array($0.cargo.prefix(8)) } == [
                [1, 1, 0x1F, 0x64, 0x05, 0x86, 0x01, 0x1F]
            ])
        #expect(await rig.session.state.sleepSchedules?.value[1] == edit)
    }

    /// Turning a slot off sends its times as they are, marked unchanged.
    @Test func turningASlotOffMarksOnlyThat() async {
        let rig = await heldRig()
        let edit = ControlIQSleepSchedule(enabled: false, days: 0x7F, startMinutes: 22 * 60, endMinutes: 7 * 60)
        #expect(await save(rig, slot: 0, edit)?.outcome == .accepted)
        #expect(rig.pump.sleepSchedulesSet.map { [$0.slot, $0.mask] } == [[0, 0b11]])
    }

    @Test func aRefusedSaveIsRefused() async {
        let rig = await heldRig { $0.sleepScheduleWriteStatus = 1 }
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x7F, startMinutes: 21 * 60, endMinutes: 7 * 60)
        #expect(await save(rig, slot: 0, edit)?.outcome == .refused)
        #expect(rig.pump.sleepSchedulesSet.isEmpty)
    }

    /// Nothing goes for a schedule the screen would refuse: the same start and end, an overlap with the other slot,
    /// no change, a slot past the two offered, or Control-IQ off.
    @Test func aRefusedEditSendsNothing() async {
        let rig = await heldRig()
        let same = ControlIQSleepSchedule(enabled: true, days: 0x7F, startMinutes: 60, endMinutes: 60)
        let overlapping = ControlIQSleepSchedule(enabled: true, days: 0x02, startMinutes: 5 * 60, endMinutes: 8 * 60)
        let unchanged = ControlIQSleepSchedule(enabled: true, days: 0x7F, startMinutes: 22 * 60, endMinutes: 7 * 60)
        #expect(await save(rig, slot: 1, same)?.outcome == .notSent)
        #expect(await save(rig, slot: 1, overlapping)?.outcome == .notSent)
        #expect(await save(rig, slot: 0, unchanged)?.outcome == .notSent)
        #expect(await save(rig, slot: 2, overlapping)?.outcome == .notSent)
        #expect(rig.pump.arrivals(of: SetSleepScheduleRequest.self).isEmpty)
        let off = await heldRig { $0.controlIQEnabled = false }
        #expect(await save(off, slot: 1, overlapping)?.outcome == .notSent)
    }

    /// While an extended bolus's later part is followed an untested write would wait for hours: neither is sent.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = Rig(
            model: .mobi,
            configure: {
                $0.unsupportedReads = []
                $0.controlIQEnabled = true
                $0.sleepSchedules[0].enabled = false
            })
        await rig.startHeld()
        await rig.run(for: 10)
        let dose = ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        guard case .started = await rig.session.deliver(dose) else {
            Issue.record("the extended bolus must start")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        // Refused up front, before the clock read a write starts with: not just withdrawn at its turn.
        let clockReads = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        #expect(await set(rig, .sleep, on: true) == ControlIQActivityChange(outcome: .notSent))
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x1F, startMinutes: 23 * 60, endMinutes: 6 * 60)
        #expect(await save(rig, slot: 1, edit) == SleepScheduleSave(outcome: .notSent))
        #expect(rig.pump.arrivals(of: TimeSinceResetRequest.self).count == clockReads)
        #expect(rig.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetSleepScheduleRequest.self).isEmpty)
    }

    /// One write at a time, read-back included: two saves each checked against the other slot as last read
    /// would both pass and overlap on the pump, so the second isn't sent.
    @Test func aSecondSaveWhileOneIsOutIsntSent() async {
        let rig = await heldRig { $0.sleepSchedules[0].enabled = false }
        // Monday 01:00 to 05:00 and Monday 02:00 to 04:00: each fits beside the other slot as read, not together.
        let first = ControlIQSleepSchedule(enabled: true, days: 0x01, startMinutes: 60, endMinutes: 5 * 60)
        let second = ControlIQSleepSchedule(enabled: true, days: 0x01, startMinutes: 2 * 60, endMinutes: 4 * 60)
        let session = rig.session
        let outcomes = await rig.run(upTo: 30) {
            async let a = session.setSleepSchedule(slot: 0, to: first)
            async let b = session.setSleepSchedule(slot: 1, to: second)
            return await [a.outcome, b.outcome]
        }
        #expect(outcomes.map { Set($0) } == [.accepted, .notSent])
        #expect(rig.pump.arrivals(of: SetSleepScheduleRequest.self).count == 1)
    }

    /// A switch pressed while a schedule save is out isn't sent either: one kind of write.
    @Test func aSwitchWhileASaveIsOutIsntSent() async {
        let rig = await heldRig { $0.sleepSchedules[0].enabled = false }
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x1F, startMinutes: 23 * 60, endMinutes: 6 * 60)
        let session = rig.session
        let outcomes = await rig.run(upTo: 30) {
            async let a = session.setSleepSchedule(slot: 1, to: edit)
            async let b = session.setControlIQActivity(.sleep, on: true)
            return await [a.outcome, b.outcome]
        }
        #expect(outcomes.map { Set($0) } == [.accepted, .notSent])
        let writes = rig.pump.arrivals(of: SetSleepScheduleRequest.self) + rig.pump.arrivals(of: SetModesRequest.self)
        #expect(writes.count == 1)
    }

    /// Control-IQ last read longer ago than its window may have changed meanwhile (a scheduled Sleep ending,
    /// say): nothing is sent on it.
    @Test func aStaleControlIQSendsNothing() async {
        let rig = await heldRig()
        rig.pump.answers[MessageKey(ControlIQInfoV2Request.self)] = .silent
        let window = await rig.session.freshness.settingsStatusStaleAfter
        await rig.run(for: window + 60, step: 5)
        // Refused for the window, not for a link that dropped meanwhile.
        #expect(await rig.session.state.link.isConnected)
        #expect(await set(rig, .sleep, on: true) == ControlIQActivityChange(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetModesRequest.self).isEmpty)
    }

    /// An unanswered write is unconfirmed, never taken, and the read after it still says what the pump runs.
    @Test func anUnansweredSwitchIsUnconfirmedWithTheRead() async {
        let rig = await heldRig()
        rig.pump.answers[MessageKey(SetModesRequest.self)] = .actedWithoutReply
        let session = rig.session
        let result = await rig.run(upTo: 150) { await session.setControlIQActivity(.sleep, on: true) }
        #expect(
            result == ControlIQActivityChange(outcome: .unconfirmed, after: .init(isEnabled: true, activity: .sleep)))
    }

    /// A read-back that doesn't come back is read again soon, not at the next timed read.
    @Test func aLostReadBackIsReadAgain() async {
        let rig = await heldRig()
        let key = MessageKey(ControlIQInfoV2Request.self)
        let reads = rig.pump.arrivals(of: ControlIQInfoV2Request.self).count
        rig.pump.nextAnswers[key] = [.silent]
        let session = rig.session
        let result = await rig.run(upTo: 150) { await session.setControlIQActivity(.sleep, on: true) }
        #expect(result == ControlIQActivityChange(outcome: .accepted))
        #expect(await session.controlIQReadBackAt == nil)
        await rig.run(for: 10, step: 1)
        #expect(rig.pump.arrivals(of: ControlIQInfoV2Request.self).count >= reads + 2)
        #expect(await session.state.controlIQ?.value.activity == .sleep)
    }

    /// The same for a schedule save: the schedules are read again soon.
    @Test func aLostScheduleReadBackIsReadAgain() async {
        let rig = await heldRig { $0.sleepSchedules[0].enabled = false }
        let key = MessageKey(ControlIQSleepScheduleRequest.self)
        let reads = rig.pump.arrivals(of: ControlIQSleepScheduleRequest.self).count
        rig.pump.nextAnswers[key] = [.silent]
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x1F, startMinutes: 23 * 60, endMinutes: 6 * 60)
        let session = rig.session
        let result = await rig.run(upTo: 150) { await session.setSleepSchedule(slot: 1, to: edit) }
        #expect(result == SleepScheduleSave(outcome: .accepted))
        #expect(await session.sleepSchedulesReadBackAt == nil)
        await rig.run(for: 10, step: 1)
        #expect(rig.pump.arrivals(of: ControlIQSleepScheduleRequest.self).count >= reads + 2)
        #expect(await session.state.sleepSchedules?.value[1] == edit)
    }

    /// A ControlIQInfo reply too short to hold its fields leaves Control-IQ as last read, never off, on either pump.
    @Test(arguments: [TestPump.mobi, .tslim])
    func aShortControlIQReplyChangesNothing(_ model: TestPump) async {
        let rig = await heldRig(model)
        #expect(await rig.session.state.controlIQ?.value.isEnabled == true)
        rig.pump.answers[MessageKey(ControlIQInfoV2Request.self)] = .cargo([0, 0, 0])
        let reads = rig.pump.arrivals(of: ControlIQInfoV2Request.self).count
        rig.pump.raisesNotices = true
        rig.pump.controlIQUserMode = 1
        await rig.run(for: 10)
        #expect(rig.pump.arrivals(of: ControlIQInfoV2Request.self).count > reads)
        #expect(await rig.session.state.controlIQ?.value == ControlIQStatus(isEnabled: true, activity: .normal))
    }

    /// A t:slim changes these on its own screen: faBolus sends it neither write.
    @Test func aTslimIsSentNeither() async {
        let rig = await heldRig(.tslim)
        #expect(await set(rig, .sleep, on: true) == ControlIQActivityChange(outcome: .notSent))
        let edit = ControlIQSleepSchedule(enabled: true, days: 0x1F, startMinutes: 23 * 60, endMinutes: 6 * 60)
        #expect(await save(rig, slot: 1, edit) == SleepScheduleSave(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetSleepScheduleRequest.self).isEmpty)
    }
}
