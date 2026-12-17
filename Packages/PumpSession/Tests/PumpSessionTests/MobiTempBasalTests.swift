import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// A temp rate set and stopped from the phone, on a pump with no screen, as Tandem's Mobi app's Temp Rate screen
/// does it: the pump's own answer decides how it went, and the basal is read again after each write. A t:slim is
/// sent none.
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

    /// The bytes are Tandem's (duration in milliseconds, then the percent), the pump takes it, and the session
    /// reads the temp rate back.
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

    /// A status-0 reply whose result isn't 0 is a refusal with its reason: Tandem's app would have called it
    /// started.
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

    /// Nothing is sent for a value the screen wouldn't offer: 100 % changes nothing, and the ranges are Tandem's.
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

    /// A t:slim changes its temp rate on its own screen: faBolus sends it neither write.
    @Test func aTslimIsSentNeither() async {
        let rig = await heldRig(.tslim)
        #expect(await start(rig, percent: 50, minutes: 30) == TempBasalStart(outcome: .notSent))
        #expect(await stop(rig) == .notSent)
        #expect(rig.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: StopTempRateRequest.self).isEmpty)
    }
}
