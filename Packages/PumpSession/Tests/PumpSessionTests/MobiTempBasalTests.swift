import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// A temp rate set and stopped from the phone, on a pump with no screen: the pump's own answer decides how it went,
/// and the basal is read again after each write. A t:slim is sent none.
@MainActor
@Suite struct MobiTempBasalTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func start(_ rig: Rig, percent: Int, minutes: Int) async -> TempBasalStart? {
        let session = rig.session
        return await rig.run(upTo: 30) { await session.setTempBasal(percent: percent, minutes: minutes) }
    }

    func stop(_ rig: Rig) async -> PumpWriteOutcome? {
        let session = rig.session
        return await rig.run(upTo: 30) { await session.stopTempBasal() }
    }

    /// The bytes are the duration in milliseconds, then the percent; the pump takes it, and the session reads the
    /// temp rate back.
    @Test func aTempRateStartsAndIsReadBack() async {
        let rig = await heldRig()
        let before = rig.pump.arrivals(of: TempRateStatusRequest.self).count
        let result = await start(rig, percent: 50, minutes: 90)
        #expect(result == TempBasalStart(outcome: .accepted))
        #expect(rig.pump.tempRatesSet.map { [$0.minutes, $0.percent] } == [[90, 50]])
        #expect(rig.pump.arrivals(of: SetTempRateRequest.self).map(\.cargo) == [[0xC0, 0x65, 0x52, 0x00, 50, 0]])
        await rig.settle()
        #expect(rig.pump.arrivals(of: TempRateStatusRequest.self).count > before)
        #expect((await rig.session.state.tempRate?.value ?? nil)?.percent == 50)
    }

    /// A status-0 reply whose result isn't 0 is a refusal with its reason, never a start.
    @Test(arguments: [(UInt8(1), TempBasalRefusal.invalidValues), (2, .pumpCannotStartNow), (3, .alreadyRunning)])
    func theResultByteRefusesIt(_ code: UInt8, _ reason: TempBasalRefusal) async {
        let rig = await heldRig { $0.tempRateResult = code }
        #expect(await start(rig, percent: 120, minutes: 30) == TempBasalStart(outcome: .refused, refusal: reason))
    }

    @Test func aRefusedStatusIsRefused() async {
        let rig = await heldRig { $0.tempRateWriteStatus = 1 }
        #expect(await start(rig, percent: 120, minutes: 30)?.outcome == .refused)
        #expect(rig.pump.tempRatesSet.isEmpty)
    }

    /// Nothing is sent for a value the screen wouldn't offer: 100 % changes nothing, and the rest are out of range.
    @Test(arguments: [(100, 30), (251, 30), (50, 14), (50, 72 * 60 + 1)])
    func outOfRangeSendsNothing(_ percent: Int, _ minutes: Int) async {
        let rig = await heldRig()
        #expect(await start(rig, percent: percent, minutes: minutes) == TempBasalStart(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
    }

    @Test func aRunningTempRateIsStopped() async {
        let rig = await heldRig { $0.tempRatePercent = 150 }
        #expect(await stop(rig) == .accepted)
        #expect(rig.pump.tempRatesStopped == 1)
        await rig.settle()
        #expect((await rig.session.state.tempRate?.value ?? nil) == nil)
    }

    /// Status 0 with no result byte, or one faBolus doesn't know, says nothing sure: unconfirmed, not "didn't
    /// start".
    @Test func aShortOrUnknownResultIsUnconfirmed() async {
        let short = await heldRig { $0.tempRateReplyShort = true }
        #expect(await start(short, percent: 120, minutes: 30) == TempBasalStart(outcome: .unconfirmed))
        let unknown = await heldRig { $0.tempRateResult = 4 }
        #expect(await start(unknown, percent: 120, minutes: 30) == TempBasalStart(outcome: .unconfirmed))
    }

    /// A second write while one is out isn't sent: one goes, the other comes back not sent.
    @Test func aSecondStartWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        let session = rig.session
        let outcomes = await rig.run(upTo: 30) {
            async let first = session.setTempBasal(percent: 50, minutes: 30)
            async let second = session.setTempBasal(percent: 60, minutes: 30)
            return await [first.outcome, second.outcome]
        }
        #expect(outcomes.map { Set($0) } == [.accepted, .notSent])
        #expect(rig.pump.arrivals(of: SetTempRateRequest.self).count == 1)
    }

    /// While an extended bolus's later part is followed an untested write would wait for hours: none is sent.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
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
        #expect(await start(rig, percent: 50, minutes: 30) == TempBasalStart(outcome: .notSent))
        #expect(await stop(rig) == .notSent)
        #expect(rig.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: StopTempRateRequest.self).isEmpty)
    }

    /// A start already waiting for its turn when a bolus begins isn't sent once the bolus holds the link: it
    /// would reach the pump only when the bolus is over, long after the press. Nothing is read back for it.
    @Test func aStartWaitingWhenABolusBeginsIsntSent() async {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        await rig.settle()
        // The clock read before the write answers late, so the bolus begins while the write waits.
        let clockReads = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        rig.pump.nextAnswers[MessageKey(TimeSinceResetRequest.self)] = [.late(seconds: 3)]
        let session = rig.session
        let start = Task { await session.setTempBasal(percent: 0, minutes: 60) }
        for _ in 0..<40 where rig.pump.arrivals(of: TimeSinceResetRequest.self).count == clockReads {
            await rig.settle()
        }
        let dose = ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        let delivery = Task { await session.deliver(dose) }
        await rig.run(for: 30, step: 1)
        guard case .started = await rig.value(of: delivery) else {
            Issue.record("the extended bolus must start")
            return
        }
        #expect(await rig.value(of: start) == TempBasalStart(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
        #expect(await session.tempRateReadBackAt == nil)
    }

    /// The write waits for its own read-back before it returns: the basal's flags first, then the temp rate
    /// they show, so the temp rate is never judged against the flags from before it.
    @Test func theReadBackIsAwaitedFlagsFirst() async {
        let rig = await heldRig()
        #expect(await start(rig, percent: 50, minutes: 90)?.outcome == .accepted)
        // No settle: only what the write itself waited for has arrived.
        let arrivals = rig.pump.arrivals
        guard let write = arrivals.lastIndex(where: { $0.opCode == SetTempRateRequest.props.opCode }) else {
            Issue.record("no SetTempRate")
            return
        }
        let after = arrivals[(write + 1)...]
        let flags = after.firstIndex { $0.opCode == CurrentBasalStatusRequest.props.opCode }
        let rate = after.firstIndex { $0.opCode == TempRateStatusRequest.props.opCode }
        #expect(flags != nil && rate != nil && flags! < rate!)
        #expect(await rig.session.tempRateReadBackAt != nil)
        #expect((await rig.session.state.tempRate?.value ?? nil)?.percent == 50)
    }

    /// A t:slim changes its temp rate on its own screen: faBolus sends it neither write.
    @Test func aTslimIsSentNeither() async {
        let rig = await heldRig(.tslim)
        #expect(await start(rig, percent: 50, minutes: 30) == TempBasalStart(outcome: .notSent))
        #expect(await stop(rig) == .notSent)
        #expect(rig.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: StopTempRateRequest.self).isEmpty)
    }

    /// A rate read without its flags says nothing about a temp rate: the state stays as old as the flags it is decided
    /// from, so an end isn't settled by it.
    @Test func aRateWithoutItsFlagsDoesntFreshenTheState() {
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        let now = then + 300
        func read<T>(_ value: T, _ at: Date) -> Observed<T> { Observed(value, measuredAt: at, receivedAt: at) }
        var parts = PumpBasalParts()
        parts.flags = read(1 << 2, then)
        parts.rate = read(0.8, then)
        #expect(parts.state?.receivedAt == then)
        parts.rate = read(1.2, now)
        #expect(parts.state?.receivedAt == then && parts.state?.measuredAt == then)
        parts.icon = read(.zeroTempRate, now)
        #expect(parts.state?.receivedAt == then)
        parts.flags = read(0, now)
        #expect(parts.state?.receivedAt == now)
    }
}
