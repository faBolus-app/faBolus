import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// Stopping and resuming insulin and loading a cartridge on a Mobi from the phone, as Tandem's Mobi app does: a
/// resume refused without a cartridge or filled tubing, every cartridge step only with therapy stopped, the
/// pump's progress followed from its control-stream messages. A t:slim gets none of these writes.
@MainActor
@Suite struct MobiTherapyTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func progress(_ rig: Rig) async -> [CartridgeProgress] {
        await rig.log.events.compactMap {
            if case .cartridgeProgress(let p) = $0 { return p }
            return nil
        }
    }

    @Test func insulinIsStoppedAndResumed() async {
        let rig = await heldRig()
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.suspendInsulin() } == .accepted)
        #expect(rig.pump.suspended)
        #expect(await rig.run(upTo: 30) { await session.resumeInsulin() } == .sent(.accepted))
        #expect(!rig.pump.suspended)
        #expect(rig.pump.arrivals(of: SuspendPumpingRequest.self).map(\.cargo) == [[]])
    }

    /// Refused before anything is sent, as Tandem's Mobi app refuses it: no cartridge, then no filled tubing.
    @Test func aResumeIsRefusedWithoutACartridgeOrFilledTubing() async {
        let rig = await heldRig {
            $0.suspended = true
            $0.cartridgeLoaded = false
        }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.resumeInsulin() } == .refused(.cartridgeNotInstalled))
        rig.pump.cartridgeLoaded = true
        rig.pump.tubingFilled = false
        #expect(await rig.run(upTo: 30) { await session.resumeInsulin() } == .refused(.tubingNotFilled))
        #expect(rig.pump.arrivals(of: ResumePumpingRequest.self).isEmpty)
    }

    /// No cartridge step while therapy delivers: stop it first.
    @Test func noCartridgeStepWhileTherapyDelivers() async {
        let rig = await heldRig()
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.deliveringTherapy() } == true)
        #expect(await rig.run(upTo: 30) { await session.startCartridgeChange() } == .notSent)
        #expect(rig.pump.arrivals(of: EnterChangeCartridgeModeRequest.self).isEmpty)
    }

    /// The whole procedure: change, load (its progress to 100 %), fill the tubing while the button is held,
    /// fill the cannula; then resume.
    @Test func aCartridgeIsChangedAndFilled() async {
        let rig = await heldRig { $0.suspended = true }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.fillCannula(units: 0.3) } == .accepted, "a fill on its own")
        #expect(await rig.run(upTo: 30) { await session.startCartridgeChange() } == .accepted)
        await rig.run(for: 3, step: 0.5)
        #expect(await progress(rig).contains(.readyForCartridge))
        // A fill before the new cartridge is in isn't sent.
        #expect(await rig.run(upTo: 30) { await session.startFillTubing() } == .notSent)
        #expect(await rig.run(upTo: 30) { await session.loadCartridge() } == .accepted)
        await rig.run(for: 4, step: 0.5)
        #expect(await progress(rig).contains(.cartridgeDetected(percent: 100)))
        #expect(await rig.run(upTo: 30) { await session.startFillTubing() } == .accepted)
        rig.pump.holdPumpButton(true)
        await rig.run(for: 1, step: 0.5)
        rig.pump.holdPumpButton(false)
        await rig.run(for: 1, step: 0.5)
        #expect(await progress(rig).suffix(2) == [.tubingFilling(true), .tubingFilling(false)])
        #expect(await rig.run(upTo: 30) { await session.finishFillTubing() } == .accepted)
        #expect(await rig.run(upTo: 30) { await session.fillCannula(units: 0.5) } == .accepted)
        await rig.run(for: 3, step: 0.5)
        #expect(await progress(rig).last == .cannulaFilled)
        #expect(rig.pump.cannulaFills == [300, 500])
        #expect(await rig.run(upTo: 30) { await session.resumeInsulin() } == .sent(.accepted))
    }

    /// A cannula fill outside 0.1 to 1.0 U is never sent.
    @Test func aCannulaFillOutsideItsRangeIsNeverSent() async {
        let rig = await heldRig { $0.suspended = true }
        let session = rig.session
        #expect(await session.fillCannula(units: 1.5) == .notSent)
        #expect(await session.fillCannula(units: 0.05) == .notSent)
        #expect(rig.pump.arrivals(of: FillCannulaRequest.self).isEmpty)
    }

    /// A t:slim is sent none of them.
    @Test func aTslimGetsNone() async {
        let rig = await heldRig(.tslim)
        let session = rig.session
        #expect(await session.suspendInsulin() == .notSent)
        #expect(await session.resumeInsulin() == .sent(.notSent))
        #expect(await session.startCartridgeChange() == .notSent)
        #expect(await session.fillCannula(units: 0.3) == .notSent)
        #expect(await session.deliveringTherapy() == nil)
        let ops: Set<UInt8> = [0x9C, 0x9A, 0x90, 0x92, 0x94, 0x96, 0x98]
        #expect(rig.pump.arrivals.allSatisfy { $0.characteristic != .control || !ops.contains($0.opCode) })
    }
}
