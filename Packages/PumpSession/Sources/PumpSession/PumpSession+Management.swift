import Foundation
import TandemLink
import TandemMessages
import faBolusCore
import os

extension PumpSession {
    /// Makes the pump beep and vibrate so the user can find it (Find My Pump: PlaySound, op 244). Only to a
    /// pump whose capabilities offer it; a t:slim gets nothing. No real Mobi is on record answering it. Not
    /// while a bolus is being prepared or goes, an extended bolus's later part included, checked again when
    /// the write's turn comes: an untested write waits while a bolus is followed, and the pump would beep
    /// hours after the press. One press at a time.
    public func findMyPump() async -> PumpWriteOutcome {
        guard connectionCapabilities?.managementActions.contains(.findMyPump) == true, state.link.isConnected,
            !bolusUnderway, preparingDose == 0
        else { return .notSent }
        return await oneAtATime(.findMyPump) {
            await signedWrite(FindMyPumpRequest()) { ($0 as? FindMyPumpResponse)?.status }
        }
    }

    /// How an unpair ended.
    public enum UnpairResult: Sendable, Equatable {
        /// The pump is forgotten here. How the DisconnectPump went: `.notSent` when none was sent.
        case forgotten(PumpWriteOutcome)
        /// Nothing was sent or forgotten: on a pump with no screen of its own a bolus is being prepared or
        /// goes, an extended bolus's later part included, or one's outcome is unsettled (`bolusKeepsThePump`).
        case refusedForBolus
        /// Another unpair is under way.
        case alreadyUnderWay
    }

    /// Unpairs: a pump whose capabilities say so is told to forget this phone first (DisconnectPump) when
    /// `tellingThePump`, and the pump is forgotten here whatever it answers, or if
    /// it can't be reached: the user asked to be done with it.
    ///
    /// On a pump with no screen of its own it is refused while a bolus only this app can stop or settle is
    /// under way (`bolusKeepsThePump`). The check is made here, with no bolus allowed to start from then until
    /// the pump is forgotten (`bolusHolds`), so none can start between the check and the DisconnectPump.
    /// `leavingUnsettledBolus` lets it go anyway while that pump isn't connected: one that is dead or lost
    /// can't stop or settle the bolus either, and the ledger keeps it blocking new boluses.
    public func unpair(tellingThePump: Bool = true, leavingUnsettledBolus: Bool = false) async -> UnpairResult {
        guard writesUnderWay.insert(.unpair).inserted else { return .alreadyUnderWay }
        bolusHolds += 1
        defer {
            bolusHolds -= 1
            writesUnderWay.remove(.unpair)
        }
        let leaving = leavingUnsettledBolus && !state.link.isConnected
        if !leaving, await bolusKeepsThePump() { return .refusedForBolus }
        var outcome = PumpWriteOutcome.notSent
        if tellingThePump, connectionCapabilities?.managementActions.contains(.unpairOnPump) == true,
            state.link.isConnected
        {
            outcome = await signedWrite(DisconnectPumpRequest(), deadline: Self.unpairWait) {
                ($0 as? DisconnectPumpResponse)?.status
            }
        }
        // A bolus the pump reported meanwhile (one started outside faBolus) withdraws a
        // DisconnectPump still waiting: nothing reached the pump, so it isn't forgotten either.
        if outcome == .notSent, !leaving, await bolusKeepsThePump() { return .refusedForBolus }
        await forgetPairing()
        return .forgotten(outcome)
    }

    /// On a pump with no screen of its own, a bolus only this app can stop or settle: one being prepared,
    /// started or followed, one the pump reports running on this connection, or one the ledger has in flight
    /// (an extended bolus's later part too, which blocks no bolus all now) or with an outcome nobody has
    /// settled. Forgetting the pump then would leave that bolus running with nothing to stop it from, and an
    /// unknown outcome blocking with no pump left to settle it from. A t:slim's own screen does both.
    func bolusKeepsThePump() async -> Bool {
        guard let model = record.pairing?.model, capabilities(model).controls == .phoneIsDisplay else {
            return false
        }
        if bolusUnderway || preparingDose > 0 { return true }
        if await ledger.ledger.allEntries.contains(where: \.blocksNewBolus) { return true }
        switch await ledger.block {
        case .bolusInProgress, .unknownOutcome: return true
        default: return false
        }
    }

    /// Runs `write` unless one of its kind is already under way, which sends nothing more.
    func oneAtATime(
        _ kind: ManagementWrite, _ write: () async -> PumpWriteOutcome
    ) async -> PumpWriteOutcome {
        guard writesUnderWay.insert(kind).inserted else { return .notSent }
        defer { writesUnderWay.remove(kind) }
        return await write()
    }

    /// How long an unpair waits for the pump's answer before forgetting it anyway: the answer changes nothing.
    static let unpairWait: TimeInterval = 10

    /// A request TandemKit builds only from values in its own ranges (nil otherwise). faBolus checks every value
    /// first, so a nil here means faBolus's range and TandemKit's disagree: the write fails closed, nothing is sent,
    /// and the log says which request it was.
    func built<Request>(_ request: Request?, _ name: StaticString) -> Request? {
        if request == nil {
            sessionLog.error("\(String(describing: name), privacy: .public) not built from its values; not sent")
        }
        return request
    }

    /// How long a management write may wait for its turn before it is answered as not sent: one that goes
    /// later than this would act well after the press. The clock read before it may wait as long for its own turn.
    static let managementWriteWait: TimeInterval = 30

    /// A read made right after a management write, waited on. It waits for its turn no longer than the write did:
    /// one held behind a bolus that started meanwhile would otherwise keep the write out, and the next one closed,
    /// for as long as that bolus runs. The routine reads bring the value in then.
    func readBack(_ read: any TandemMessages.Message) async -> RequestResult {
        await exchange(read, priority: isSuspected(read) ? .probe : .user, longestWait: Self.managementWriteWait)
    }

    /// The pump's clock read before a signed write. For a write that mustn't go during a bolus it is held to the
    /// write's own rules: waiting out a bolus here, unbounded, would send the write after that bolus, long after the
    /// press. Stopping insulin waits for nothing: a read that didn't get its turn never holds it back.
    private func clockBeforeWrite(deadline: TimeInterval?, notDuringBolus: Bool) async -> RequestResult {
        await exchange(
            TimeSinceResetRequest(), priority: .user, deadline: deadline, notDuringBolus: notDuringBolus,
            longestWait: Self.managementWriteWait)
    }

    /// Sends one signed management write with the grant its own risk needs, after reading the pump's clock
    /// (a signed request is checked against it), and reads its status: 0 is the pump taking it. It is never
    /// sent once a bolus is being prepared, started or followed when its turn comes, or once it has waited
    /// `managementWriteWait` for it: it comes back `.notSent` then.
    ///
    /// - Parameters:
    ///   - notDuringBolus: false only for a write meant to act on a running bolus (stopping insulin).
    ///   - stillWanted: asked when the write's turn has come, just before it goes; false sends nothing. A write made
    ///     with no tap may wait behind other requests, and must not reach the pump after what asked for it has ended.
    ///     `Task.isCancelled` in it says whether the caller was cancelled, though the queue asks from its own task.
    func signedWrite(
        _ request: any TandemMessages.Message, deadline: TimeInterval? = nil, notDuringBolus: Bool = true,
        status: (any TandemMessages.Message) -> Int?, stillWanted: (@Sendable () async -> Bool)? = nil
    ) async -> PumpWriteOutcome {
        Self.writeOutcome(
            await signedWriteResult(
                request, deadline: deadline, notDuringBolus: notDuringBolus, stillWanted: stillWanted),
            status: status)
    }

    /// `signedWrite` before its status is read: the link's own result, which says why one wasn't sent.
    func signedWriteResult(
        _ request: any TandemMessages.Message, deadline: TimeInterval? = nil, notDuringBolus: Bool = true,
        stillWanted: (@Sendable () async -> Bool)? = nil
    ) async -> RequestResult {
        let clockRead = await clockBeforeWrite(deadline: deadline, notDuringBolus: notDuringBolus)
        // Withdrawn while it waited its turn, so the write would be too. One the pump left unanswered still lets the
        // write go.
        if notDuringBolus, case .notSent(.cancelled) = clockRead { return clockRead }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let asked = stillWanted.map { stillWanted -> @Sendable () async -> Bool in
            {
                await Task {
                    if cancelled.withLock({ $0 }) { withUnsafeCurrentTask { $0?.cancel() } }
                    return await stillWanted()
                }.value
            }
        }
        return await withTaskCancellationHandler {
            await exchange(
                request, allowing: request.operationRisk, priority: .user, deadline: deadline,
                notDuringBolus: notDuringBolus, longestWait: Self.managementWriteWait, stillWanted: asked)
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Sends one signed management write built from the pump's seconds since boot, read first: a signed request is
    /// checked against the pump's clock, and an entry carries the time it was made. Nothing goes when that read
    /// doesn't come back, or when TandemKit won't build the request from its values (`build` gives nil; `built`
    /// logs it). As every other management write, it is never sent once a bolus is being prepared, started or
    /// followed when its turn comes, or once it has waited `managementWriteWait` for it.
    func signedWrite(
        stampedWith build: (UInt32) -> (any TandemMessages.Message)?, deadline: TimeInterval? = nil,
        status: (any TandemMessages.Message) -> Int?
    ) async -> PumpWriteOutcome {
        guard case .reply(let reply) = await clockBeforeWrite(deadline: deadline, notDuringBolus: true),
            let time = reply.message as? TimeSinceResetResponse,
            let request = built(build(time.pumpTimeSinceReset), "stamped write")
        else { return .notSent }
        return Self.writeOutcome(
            await exchange(
                request, allowing: request.operationRisk, priority: .user, deadline: deadline, notDuringBolus: true,
                longestWait: Self.managementWriteWait),
            status: status)
    }

    static func writeOutcome(
        _ result: RequestResult, status: (any TandemMessages.Message) -> Int?
    ) -> PumpWriteOutcome {
        switch result {
        case .reply(let reply): return status(reply.message) == 0 ? .accepted : .refused
        // The undefined code (0) says nothing definite.
        case .pumpError(let error): return error.errorCodeId == 0 ? .unconfirmed : .refused
        case .notSent: return .notSent
        case .unknown: return .unconfirmed
        }
    }
}
