import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// How a resume ended.
public enum ResumeOutcome: Sendable, Hashable {
    /// Refused before anything was sent, as Tandem's Mobi app refuses it.
    case refused(ResumeRefusal)
    /// Sent, and how the pump answered.
    case sent(PumpWriteOutcome)
}

extension PumpSession {
    private func manages(_ action: PumpManagementAction) -> Bool {
        connectionCapabilities?.managementActions.contains(action) == true && state.link.isConnected
    }

    /// The pump's status, read fresh: what delivers and whether a cartridge is in and filled. Nil when it
    /// doesn't answer.
    func freshPumpStatus() async -> PumpStatusResponse? {
        guard case .reply(let reply) = await exchange(PumpStatusRequest(), priority: .user),
            let status = reply.message as? PumpStatusResponse, status.cargo.count >= PumpStatusResponse.props.size
        else { return nil }
        return status
    }

    /// The pump is delivering therapy (PumpStatus bit 0), read fresh; nil when it doesn't answer. A cartridge
    /// step needs it stopped first, as Tandem's Mobi app asks.
    public func deliveringTherapy() async -> Bool? {
        guard manages(.cartridgeChange) || manages(.suspendResume) else { return nil }
        return await freshPumpStatus()?.isDeliveringTherapy
    }

    /// Whether insulin is stopped, read fresh (CurrentBasalStatus); nil when it doesn't answer. The state is
    /// decided from that reply with the last icon, so it may be dated by the icon: the reply's own time says
    /// it was read for this question.
    public func readInsulinStopped() async -> Bool? {
        guard manages(.suspendResume) else { return nil }
        let asked = clock()
        guard case .reply = await exchange(CurrentBasalStatusRequest(), priority: .user),
            let rate = basalParts.rate, rate.receivedAt >= asked, let read = state.basalDeliveryState
        else { return nil }
        return read.value.isSuspended
    }

    /// Where the pump is in a cartridge procedure, read fresh (LoadStatus), as Tandem's Mobi app reads it to carry
    /// on a procedure left part way: nil when it doesn't answer.
    public func readLoadProcedure() async -> LoadProcedure? {
        guard manages(.cartridgeChange),
            case .reply(let reply) = await exchange(LoadStatusRequest(), priority: .user),
            let load = reply.message as? LoadStatusResponse, load.cargo.count >= LoadStatusResponse.props.size
        else { return nil }
        return LoadProcedure(loadState: load.loadStateId, primeStatus: load.primeStatusId)
    }

    /// Stops all insulin delivery (SuspendPumping), as Tandem's Mobi app's Stop Insulin does, then reads the
    /// basal and pump status, as it does. It goes during a bolus too: stopping insulin is how one is stopped.
    /// It is the safety stop, so another therapy write waiting for its answer never holds it back; only a stop
    /// already under way does.
    public func suspendInsulin() async -> PumpWriteOutcome {
        guard manages(.suspendResume) else { return .notSent }
        let outcome = await oneAtATime(.suspend) {
            await signedWrite(SuspendPumpingRequest(), notDuringBolus: false) {
                ($0 as? SuspendPumpingResponse)?.status
            }
        }
        if outcome == .accepted { deliveryChanged() }
        if outcome != .notSent { readTherapyState() }
        return outcome
    }

    /// Resumes insulin (ResumePumping), refused first as Tandem's Mobi app refuses it: no cartridge, or its
    /// tubing not filled, from a fresh read of the pump's status.
    public func resumeInsulin() async -> ResumeOutcome {
        guard manages(.suspendResume), writesUnderWay.insert(.therapy).inserted else { return .sent(.notSent) }
        defer { writesUnderWay.remove(.therapy) }
        // Without the pump's status nothing is sent: the refusals can't be judged.
        guard let status = await freshPumpStatus() else { return .sent(.notSent) }
        if !status.isCartridgeInstalled { return .refused(.cartridgeNotInstalled) }
        if !status.isReadyForTherapy { return .refused(.tubingNotFilled) }
        let outcome = await signedWrite(ResumePumpingRequest()) { ($0 as? ResumePumpingResponse)?.status }
        if outcome == .accepted { deliveryChanged() }
        readTherapyState()
        return .sent(outcome)
    }

    /// Starts a cartridge change (Tandem's ChangeCartridge, op 144). Only with therapy stopped; the pump then
    /// says when the old cartridge may come out (`CartridgeProgress.readyForCartridge`). A tubing fill left
    /// under way is ended first, as Tandem's Mobi app ends it from a fresh LoadStatus read: PrimeTubingSuspend
    /// (op 238) unless the fill is already paused, then SuspendPumping, then the change. A read that doesn't
    /// come back sends nothing, and a write the pump doesn't take stops the sequence there.
    public func startCartridgeChange() async -> PumpWriteOutcome {
        guard manages(.cartridgeChange), writesUnderWay.insert(.therapy).inserted else { return .notSent }
        defer { writesUnderWay.remove(.therapy) }
        guard case .reply(let reply) = await exchange(LoadStatusRequest(), priority: .user),
            let load = reply.message as? LoadStatusResponse, load.cargo.count >= LoadStatusResponse.props.size
        else { return .notSent }
        if load.loadStateId == LoadStatusResponse.primeTubingLoadState {
            if load.needsPrimeTubingSuspend {
                let paused = await signedWrite(PrimeTubingSuspendRequest()) {
                    ($0 as? PrimeTubingSuspendResponse)?.statusCode
                }
                guard paused == .accepted else {
                    readTherapyState()
                    return paused
                }
            }
            let stopped = await signedWrite(SuspendPumpingRequest()) { ($0 as? SuspendPumpingResponse)?.status }
            guard stopped == .accepted else {
                readTherapyState()
                return stopped
            }
        }
        return await cartridgeStep(EnterChangeCartridgeModeRequest(), needsCartridge: false, claimed: true) {
            ($0 as? EnterChangeCartridgeModeResponse)?.status
        }
    }

    /// The new cartridge is in (Tandem's LoadCartridge, op 146): the pump detects it and reports its progress.
    public func loadCartridge() async -> PumpWriteOutcome {
        await cartridgeStep(ExitChangeCartridgeModeRequest(), needsCartridge: false) {
            ($0 as? ExitChangeCartridgeModeResponse)?.status
        }
    }

    /// Starts filling the tubing (Tandem's PrimeTubing, op 148): the user holds the pump button. Only once a
    /// cartridge change has completed (PumpStatus bit 4), as Tandem's Mobi app offers it.
    public func startFillTubing() async -> PumpWriteOutcome {
        await cartridgeStep(EnterFillTubingModeRequest(), needsCartridge: true) {
            ($0 as? EnterFillTubingModeResponse)?.status
        }
    }

    /// The user saw drops at the end of the tubing (Tandem's PrimeTubingComplete, op 150).
    public func finishFillTubing() async -> PumpWriteOutcome {
        await cartridgeStep(ExitFillTubingModeRequest(), needsCartridge: true) {
            ($0 as? ExitFillTubingModeResponse)?.status
        }
    }

    /// Fills the cannula (Tandem's PrimeCannula, op 152) with 0.1 to 1.0 U. Only once a cartridge change has
    /// completed.
    public func fillCannula(units: Double) async -> PumpWriteOutcome {
        guard let milliunits = CannulaFill.milliunits(units),
            let request = built(try? FillCannulaRequest(primeSize: milliunits), "FillCannulaRequest")
        else { return .notSent }
        return await cartridgeStep(request, needsCartridge: true) { ($0 as? FillCannulaResponse)?.status }
    }

    /// A cartridge step: never while therapy delivers (a fresh status read; one that doesn't come back sends
    /// nothing), and a fill only once a cartridge change has completed. One therapy write at a time, so a second
    /// tap can't send a step, a cannula fill above all, twice; `claimed` when the caller already holds the turn.
    private func cartridgeStep(
        _ request: any TandemMessages.Message, needsCartridge: Bool, claimed: Bool = false,
        status: (any TandemMessages.Message) -> Int?
    ) async -> PumpWriteOutcome {
        guard claimed || writesUnderWay.insert(.therapy).inserted else { return .notSent }
        defer { if !claimed { writesUnderWay.remove(.therapy) } }
        guard manages(.cartridgeChange), let pump = await freshPumpStatus(), !pump.isDeliveringTherapy,
            !needsCartridge || pump.isCartridgeChangeCompleted
        else { return .notSent }
        let outcome = await signedWrite(request, status: status)
        readTherapyState()
        return outcome
    }

    /// The pump took a suspend or resume: the home screen's icon was from before it, so on a pump whose plan
    /// takes the state from the basal status's flags, the flags decide from the basal status read next until
    /// the mirror is read again. A suspension the pump just ended isn't shown from the icon.
    func deliveryChanged() {
        guard readPlan.basal == .basalStatusFlags else { return }
        basalParts.icon = nil
    }

    /// After a suspend, resume or cartridge step, what delivers is read again, as Tandem's Mobi app reads it.
    private func readTherapyState() {
        let reads: [any TandemMessages.Message] = [
            CurrentBasalStatusRequest(), PumpStatusRequest(), LoadStatusRequest()
        ]
        for read in reads where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) }) {
            enqueue([read], priority: .status)
        }
    }

    /// The pump's control-stream messages during a cartridge change or fill. One whose signature didn't verify
    /// may be another app's, so it says nothing.
    func controlStream(_ reply: LinkReply) {
        guard !reply.unverifiedSignature, manages(.cartridgeChange) else { return }
        let progress: CartridgeProgress? =
            switch reply.message {
            case let m as EnterChangeCartridgeModeStateStreamResponse: m.stateId == 2 ? .readyForCartridge : nil
            case let m as DetectingCartridgeStateStreamResponse: .cartridgeDetected(percent: m.percentComplete)
            case let m as FillTubingStateStreamResponse: .tubingFilling(m.buttonState == 1)
            case let m as FillCannulaStateStreamResponse: m.stateId == 2 ? .cannulaFilled : nil
            default: nil
            }
        if let progress { emit(.cartridgeProgress(progress)) }
    }
}
