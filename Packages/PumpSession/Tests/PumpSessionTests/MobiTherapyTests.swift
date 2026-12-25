import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// Stopping and resuming insulin and loading a cartridge on a Mobi from the phone: a resume refused without a
/// cartridge or filled tubing, every cartridge step only with therapy stopped, the pump's progress followed from
/// its control-stream messages. A t:slim gets none of these writes.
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

    /// A resume the pump took ends a suspension its home-screen icon still showed: the basal status read next
    /// decides until the mirror is read again.
    @Test func aResumeEndsASuspensionTheIconStillShows() async {
        let rig = await heldRig {
            $0.suspended = true
            $0.basalIcon = 4
        }
        let session = rig.session
        #expect(await session.state.basalDeliveryState?.value == .suspended)
        #expect(await rig.run(upTo: 30) { await session.resumeInsulin() } == .sent(.accepted))
        await rig.settle()
        #expect(await session.state.basalDeliveryState?.value.isSuspended == false)
    }

    /// Insulin stopped is answered from the basal status just read, though the state rests on an older icon:
    /// Basal-IQ's suspension isn't the user's stop.
    @Test func insulinStoppedIsAnsweredBesideAnOlderIcon() async {
        let rig = await heldRig { $0.basalIcon = 5 }
        let session = rig.session
        #expect(await session.state.basalDeliveryState?.value == .basalIQSuspended)
        await rig.run(for: 60)
        #expect(await rig.run(upTo: 10) { await session.readInsulinStopped() } == false)
    }

    /// A second cartridge step while one waits for its answer sends nothing: two taps can't fill the cannula
    /// twice.
    @Test func aSecondStepWhileOneGoesSendsNothing() async {
        let rig = await heldRig {
            $0.suspended = true
            $0.answers[MessageKey(FillCannulaRequest.self)] = .late(seconds: 5)
        }
        let session = rig.session
        let first = Task { await session.fillCannula(units: 0.3) }
        await rig.run(for: 2)
        #expect(await rig.run(upTo: 10) { await session.fillCannula(units: 0.3) } == .notSent)
        // The safety stop is never held back by a step waiting for its answer.
        #expect(await rig.run(upTo: 20) { await session.suspendInsulin() } == .accepted)
        await rig.run(for: 10)
        #expect(await rig.value(of: first) == .accepted)
        #expect(rig.pump.arrivals(of: FillCannulaRequest.self).count == 1)
    }

    /// Where a cartridge change left part way stands, read from the pump.
    @Test func theLoadProcedureIsReadFromThePump() async {
        let rig = await heldRig { $0.suspended = true }
        let session = rig.session
        #expect(await rig.run(upTo: 10) { await session.readLoadProcedure() } == LoadProcedure.none)
        #expect(await rig.run(upTo: 30) { await session.startCartridgeChange() } == .accepted)
        #expect(await rig.run(upTo: 10) { await session.readLoadProcedure() } == .changingCartridge)
        #expect(await rig.run(upTo: 10) { await session.readInsulinStopped() } == true)
    }

    /// Refused before anything is sent: no cartridge, then no filled tubing.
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

    /// Stop Insulin reaches the pump at once while a bolus of the phone's is being delivered: held until the bolus
    /// ended, as other management writes are, it would stop nothing.
    @Test func stoppingInsulinIsNeverHeldWhileABolusIsDelivered() async {
        let rig = await heldRig()
        let session = rig.session
        _ = await session.deliver(composed(5.0))
        await rig.run(for: rig.pump.pendingSeconds + 3)
        #expect(rig.pump.activeBolus != nil)
        let stop = Task { await session.suspendInsulin() }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: SuspendPumpingRequest.self).count == 1)
        #expect(rig.pump.suspended)
        #expect(await rig.value(of: stop) == .accepted)
    }

    /// A drop recorded against the suspend, by an earlier version say, leaves it untested on this pump: it still
    /// goes at once during a bolus, where any other untested write waits.
    @Test func aStrikeAgainstTheSuspendNeverHoldsStopInsulin() async {
        let rig = await heldRig()
        let session = rig.session
        await session.recordStrikeForTest(MessageKey(SuspendPumpingRequest.self))
        #expect(await session.isUntested(SuspendPumpingRequest()))
        _ = await session.deliver(composed(5.0))
        await rig.run(for: rig.pump.pendingSeconds + 3)
        #expect(rig.pump.activeBolus != nil)
        let stop = Task { await session.suspendInsulin() }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: SuspendPumpingRequest.self).count == 1)
        #expect(await rig.value(of: stop) == .accepted)
    }

    /// During an extended bolus's later part, which blocks no bolus all now, no cartridge step goes (therapy still
    /// delivers), and Stop Insulin goes, with no check for a bolus. The pump ends the later part (the scripted
    /// pump's guess of a suspend), and the ledger settles it with what it delivered.
    @Test func stopInsulinDuringALaterPartEndsItAndSettlesIt() async {
        let rig = await heldRig()
        let session = rig.session
        let key = RemoteBolusLedger.Key(peerId: "phone", requestId: "phone-1")
        let dose = ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        #expect(await session.deliver(dose) == .started(key, .delivering))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        #expect(await session.ledger.ledger.entry(key)?.isInLaterPart == true)
        #expect(await rig.run(upTo: 30) { await session.startCartridgeChange() } == .notSent)
        #expect(rig.pump.arrivals(of: EnterChangeCartridgeModeRequest.self).isEmpty)

        await rig.run(for: 600, step: 5)
        #expect(await rig.run(upTo: 30) { await session.suspendInsulin() } == .accepted)
        #expect(rig.pump.suspended && rig.pump.activeExtended == nil)
        await rig.run(for: 120, step: 5)
        guard case .stopped(let delivered, let requested)? = await session.ledger.ledger.outcome(key) else {
            Issue.record("expected the extended bolus stopped")
            return
        }
        #expect(requested == 2.5 && delivered > 0.5 && delivered < 2.5)
        #expect(await session.ledger.block == nil)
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
        // With no fill under way, a change is sent on its own.
        #expect(rig.pump.arrivals(of: PrimeTubingSuspendRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SuspendPumpingRequest.self).isEmpty)
    }

    /// A real Mobi with its new cartridge in and detected didn't get past the check for "change completed", so the
    /// tubing fill was never sent. The fill goes without it, and the rest of the change after it.
    @Test func theTubingFillsBeforeThePumpSaysTheChangeIsCompleted() async {
        let rig = await heldRig { $0.suspended = true }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.startCartridgeChange() } == .accepted)
        await rig.run(for: 3, step: 0.5)
        #expect(await rig.run(upTo: 30) { await session.loadCartridge() } == .accepted)
        await rig.run(for: 4, step: 0.5)
        rig.pump.cartridgeChangeCompleted = false
        // The cannula fill goes into the body: not before the tubing is filled.
        #expect(await rig.run(upTo: 30) { await session.fillCannula(units: 0.3) } == .notSent)
        #expect(await rig.run(upTo: 30) { await session.startFillTubing() } == .accepted)
        #expect(await rig.run(upTo: 30) { await session.finishFillTubing() } == .accepted)
        #expect(await rig.run(upTo: 30) { await session.fillCannula(units: 0.3) } == .accepted)
        #expect(rig.pump.cannulaFills == [300])
        #expect(await rig.run(upTo: 30) { await session.resumeInsulin() } == .sent(.accepted))
    }

    /// A change that was sent holds the tubing fill back only while the pump is at swapping the cartridge: one it never
    /// did, or that was finished another way, doesn't.
    @Test func aChangeThePumpIsPastDoesNotHoldTheTubingFill() async {
        let rig = await heldRig { $0.suspended = true }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.startCartridgeChange() } == .accepted)
        await rig.run(for: 3, step: 0.5)
        #expect(await rig.run(upTo: 30) { await session.readLoadProcedure() } == .changingCartridge)
        #expect(await rig.run(upTo: 30) { await session.startFillTubing() } == .notSent)
        #expect(await session.cartridgeStepProblem == .newCartridgeNotIn)
        // The new one goes in without faBolus, and the pump doesn't say the change is completed.
        rig.pump.cartridgeLoaded = true
        #expect(await rig.run(upTo: 30) { await session.readLoadProcedure() } != .changingCartridge)
        #expect(await rig.run(upTo: 30) { await session.startFillTubing() } == .accepted)
    }

    /// A step the link won't send isn't one the pump left unanswered: trying again never helps.
    @Test func aStepNeverSentToThisPumpIsSaidAsThat() {
        for reason in [NotSentReason.unsupported, .sittingOut, .probeStopped, .signedWriteNotAllowed] {
            #expect(PumpSession.problem(notSent: reason) == .notTaken)
        }
        #expect(PumpSession.problem(notSent: .cancelled) == .busy)
        #expect(PumpSession.problem(notSent: .connectionLost) == .notConnected)
    }

    /// Opened again part way, with nothing remembered of the change: the pump decides on the tubing fill, but not while
    /// it delivers.
    @Test func aTubingFillAfterARelaunchIsThePumpsToDecide() async {
        let rig = await heldRig {
            $0.suspended = true
            $0.cartridgeChangeCompleted = false
            $0.tubingFilled = false
        }
        #expect(await rig.run(upTo: 30) { await rig.session.startFillTubing() } == .accepted)
        let refusing = await heldRig {
            $0.suspended = true
            $0.cartridgeChangeCompleted = false
            $0.therapyWriteStatus = 1
        }
        #expect(await refusing.run(upTo: 30) { await refusing.session.startFillTubing() } == .refused)
        let delivering = await heldRig { $0.cartridgeChangeCompleted = false }
        #expect(await delivering.run(upTo: 30) { await delivering.session.startFillTubing() } == .notSent)
        #expect(delivering.pump.arrivals(of: EnterFillTubingModeRequest.self).isEmpty)
        #expect(await delivering.session.controlMessageLog.contains { $0.request == "EnterFillTubingModeRequest" })
    }

    /// A change while a tubing fill is under way ends the fill first: PrimeTubingSuspend, then SuspendPumping, then
    /// ChangeCartridge. A fill already paused isn't paused again.
    @Test func aChangeDuringAFillEndsTheFillFirst() async {
        let rig = await heldRig { $0.suspended = true }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.startFillTubing() } == .accepted)
        #expect(await rig.run(upTo: 30) { await session.startCartridgeChange() } == .accepted)
        let ops = rig.pump.arrivals.filter { $0.characteristic == .control }.map(\.opCode).filter {
            [
                PrimeTubingSuspendRequest.props.opCode, SuspendPumpingRequest.props.opCode,
                EnterChangeCartridgeModeRequest.props.opCode
            ].contains($0)
        }
        #expect(
            ops == [
                PrimeTubingSuspendRequest.props.opCode, SuspendPumpingRequest.props.opCode,
                EnterChangeCartridgeModeRequest.props.opCode
            ])
        #expect(rig.pump.arrivals(of: PrimeTubingSuspendRequest.self).map(\.cargo) == [[]])

        let paused = await heldRig {
            $0.suspended = true
            $0.fillTubingStatus = UInt8(LoadStatusResponse.primeTubingSuspendedStatus)
        }
        #expect(await paused.run(upTo: 30) { await paused.session.startCartridgeChange() } == .accepted)
        #expect(paused.pump.arrivals(of: PrimeTubingSuspendRequest.self).isEmpty)
        #expect(paused.pump.arrivals(of: SuspendPumpingRequest.self).count == 1)
    }

    /// A PrimeTubingSuspend the pump refuses stops the sequence: no suspend and no change follow.
    @Test func aRefusedPrimeTubingSuspendStopsTheChange() async {
        let rig = await heldRig {
            $0.suspended = true
            $0.fillTubingStatus = 2
            $0.primeTubingSuspendStatus = 1
        }
        #expect(await rig.run(upTo: 30) { await rig.session.startCartridgeChange() } == .refused)
        #expect(rig.pump.arrivals(of: SuspendPumpingRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: EnterChangeCartridgeModeRequest.self).isEmpty)
    }

    /// The fill alerts' ids are the pump's AlertStatus bits.
    @Test func theFillAlertsAreThePumpsBits() {
        #expect(FillAlert.primeLimit.alertId == AlertStatusResponse.primeLimitBit)
        #expect(FillAlert.incompleteTubing.alertId == AlertStatusResponse.incompleteTubingBit)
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
