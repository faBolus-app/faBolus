import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// How a resume ended.
public enum ResumeOutcome: Sendable, Hashable {
    /// Refused before anything was sent.
    case refused(ResumeRefusal)
    /// Sent, and how the pump answered.
    case sent(PumpWriteOutcome)
}

extension PumpSession {
    func manages(_ action: PumpManagementAction) -> Bool {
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
    /// step goes only with it stopped.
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

    /// Where the pump is in a cartridge procedure, read fresh (LoadStatus), to carry
    /// on a procedure left part way: nil when it doesn't answer.
    public func readLoadProcedure() async -> LoadProcedure? {
        guard manages(.cartridgeChange),
            case .reply(let reply) = await exchange(LoadStatusRequest(), priority: .user),
            let load = reply.message as? LoadStatusResponse, load.cargo.count >= LoadStatusResponse.props.size
        else { return nil }
        let procedure = LoadProcedure(loadState: load.loadStateId, primeStatus: load.primeStatusId)
        // The pump isn't at swapping the cartridge, whatever was last sent from here: the change may never have
        // happened, or been finished another way.
        if procedure != .changingCartridge { cartridgeIsOut = false }
        return procedure
    }

    /// Stops all insulin delivery (SuspendPumping), then reads the basal and pump status. It goes during a
    /// bolus too: stopping insulin is how one is stopped. It is the safety stop, so another therapy write
    /// waiting for its answer never holds it back; only a stop already under way does.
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

    /// Resumes insulin (ResumePumping), refused first when there is no cartridge or its tubing isn't filled,
    /// from a fresh read of the pump's status.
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

    /// Starts a cartridge change (op 144). Only with therapy stopped; the pump then says when the old
    /// cartridge may come out (`CartridgeProgress.readyForCartridge`). A tubing fill left under way is ended
    /// first, going by a fresh LoadStatus read: PrimeTubingSuspend (op 238) unless the fill is already paused,
    /// then SuspendPumping, then the change. A read that doesn't come back sends nothing, and a write the pump
    /// doesn't take stops the sequence there.
    public func startCartridgeChange() async -> PumpWriteOutcome {
        cartridgeStepProblem = nil
        guard manages(.cartridgeChange) else { return heldBack(.notConnected) }
        guard writesUnderWay.insert(.therapy).inserted else { return heldBack(.busy) }
        defer { writesUnderWay.remove(.therapy) }
        guard case .reply(let reply) = await exchange(LoadStatusRequest(), priority: .user),
            let load = reply.message as? LoadStatusResponse, load.cargo.count >= LoadStatusResponse.props.size
        else { return heldBack(.noAnswer) }
        if load.loadStateId == LoadStatusResponse.primeTubingLoadState {
            if load.needsPrimeTubingSuspend {
                let result = await signedWriteResult(PrimeTubingSuspendRequest())
                let paused = Self.writeOutcome(result) { ($0 as? PrimeTubingSuspendResponse)?.statusCode }
                guard paused == .accepted else {
                    await noteWhyNot(paused, result)
                    readTherapyState()
                    return paused
                }
            }
            let result = await signedWriteResult(SuspendPumpingRequest())
            let stopped = Self.writeOutcome(result) { ($0 as? SuspendPumpingResponse)?.status }
            guard stopped == .accepted else {
                await noteWhyNot(stopped, result)
                readTherapyState()
                return stopped
            }
        }
        let outcome = await cartridgeStep(EnterChangeCartridgeModeRequest(), claimed: true) {
            ($0 as? EnterChangeCartridgeModeResponse)?.status
        }
        if outcome == .accepted || outcome == .unconfirmed { cartridgeIsOut = true }
        return outcome
    }

    /// The new cartridge is in (op 146): the pump detects it and reports its progress.
    public func loadCartridge() async -> PumpWriteOutcome {
        let outcome = await cartridgeStep(ExitChangeCartridgeModeRequest()) {
            ($0 as? ExitChangeCartridgeModeResponse)?.status
        }
        if outcome == .accepted || outcome == .unconfirmed { cartridgeIsOut = false }
        return outcome
    }

    /// Starts filling the tubing (op 148): the user holds the pump button. Not between taking the old cartridge out
    /// and putting the new one in; otherwise the pump decides. PumpStatus bit 4 (change completed) isn't asked for: a
    /// real Mobi's fill was never sent with its new cartridge in and detected, most likely for want of it.
    public func startFillTubing() async -> PumpWriteOutcome {
        await cartridgeStep(EnterFillTubingModeRequest(), unless: tubingHold) {
            ($0 as? EnterFillTubingModeResponse)?.status
        }
    }

    /// The user saw drops at the end of the tubing (op 150).
    public func finishFillTubing() async -> PumpWriteOutcome {
        await cartridgeStep(ExitFillTubingModeRequest(), unless: tubingHold) {
            ($0 as? ExitFillTubingModeResponse)?.status
        }
    }

    private func tubingHold(_ pump: PumpStatusResponse) -> CartridgeStepProblem? {
        !cartridgeIsOut || pump.isCartridgeChangeCompleted || pump.isFillTubingAllowed ? nil : .newCartridgeNotIn
    }

    /// Fills the cannula (op 152) with 0.1 to 1.0 U. It goes into the body, so only once the pump says that the change
    /// is completed, or that a cartridge is in and its tubing filled, as for a resume.
    public func fillCannula(units: Double) async -> PumpWriteOutcome {
        guard let milliunits = CannulaFill.milliunits(units),
            let request = built(try? FillCannulaRequest(primeSize: milliunits), "FillCannulaRequest")
        else { return .notSent }
        return await cartridgeStep(
            request,
            unless: {
                $0.isCartridgeChangeCompleted || ($0.isCartridgeInstalled && $0.isReadyForTherapy)
                    ? nil : .tubingNotFilled
            },
            status: { ($0 as? FillCannulaResponse)?.status })
    }

    /// A cartridge step: never while therapy delivers (a fresh status read; one that doesn't come back sends
    /// nothing), nor when `unless` finds a reason in that status. One therapy write at a time, so a second tap can't send a
    /// step, a cannula fill above all, twice; `claimed` when the caller already holds the turn.
    private func cartridgeStep(
        _ request: any TandemMessages.Message, claimed: Bool = false,
        unless hold: (PumpStatusResponse) -> CartridgeStepProblem? = { _ in nil },
        status: (any TandemMessages.Message) -> Int?
    ) async -> PumpWriteOutcome {
        cartridgeStepProblem = nil
        guard claimed || writesUnderWay.insert(.therapy).inserted else { return heldBack(.busy) }
        defer { if !claimed { writesUnderWay.remove(.therapy) } }
        guard manages(.cartridgeChange) else { return heldBack(.notConnected) }
        guard let pump = await freshPumpStatus() else { return heldBack(.noAnswer) }
        if let problem = pump.isDeliveringTherapy ? .insulinRunning : hold(pump) {
            // Which flags held it back: what a Mobi sets when during a change isn't on record.
            #if DEBUG
            logHeldBack(request, pumpStatus: pump.bitmask)
            #endif
            return heldBack(problem)
        }
        let result = await signedWriteResult(request)
        let outcome = Self.writeOutcome(result, status: status)
        await noteWhyNot(outcome, result)
        readTherapyState()
        return outcome
    }

    /// A step that wasn't sent, and why. A link that has gone since is the reason, whatever else was missing.
    private func heldBack(_ problem: CartridgeStepProblem) -> PumpWriteOutcome {
        cartridgeStepProblem = state.link.isConnected ? problem : .notConnected
        return .notSent
    }

    /// Why a step the session tried didn't go. After a refusal the pump's alarms are read, for a condition that would
    /// explain it: the refusal itself gives no reason.
    private func noteWhyNot(_ outcome: PumpWriteOutcome, _ result: RequestResult) async {
        switch outcome {
        case .accepted, .unconfirmed: cartridgeStepProblem = nil
        case .notSent:
            guard case .notSent(let reason) = result else { return }
            _ = heldBack(Self.problem(notSent: reason))
        case .refused:
            var condition: CartridgeStepProblem.PumpCondition?
            if case .reply(let reply) = await exchange(AlarmStatusRequest(), priority: .user),
                let alarms = reply.message as? AlarmStatusResponse, alarms.cargo.count >= AlarmStatusResponse.props.size
            {
                condition = .init(alarms: alarms.bitmap)
            }
            cartridgeStepProblem = .refused(condition)
        }
    }

    /// A step the link didn't send: it waited too long for its turn, the link wasn't up, or the link never sends it to
    /// this pump, as after an error the pump answered it with.
    static func problem(notSent reason: NotSentReason) -> CartridgeStepProblem {
        switch reason {
        case .cancelled: return .busy
        case .notReady, .identityUnknown, .connectionLost: return .notConnected
        case .writeBlocked, .signedWriteNotAllowed, .unsupported, .sittingOut, .probeStopped,
            .characteristicUnavailable, .encodingFailed:
            return .notTaken
        }
    }

    /// The pump took a suspend or resume: the home screen's icon was from before it, so on a pump whose plan
    /// takes the state from the basal status's flags, the flags decide from the basal status read next until
    /// the mirror is read again. A suspension the pump just ended isn't shown from the icon.
    func deliveryChanged() {
        guard readPlan.basal == .basalStatusFlags else { return }
        basalParts.icon = nil
    }

    /// After a suspend, resume or cartridge step, what delivers is read again.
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
