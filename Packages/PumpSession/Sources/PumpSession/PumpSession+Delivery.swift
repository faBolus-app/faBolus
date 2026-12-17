import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// How a request to deliver ended, as far as the session took it.
public enum DeliveryResult: Sendable, Equatable {
    /// Recorded in the ledger; the outcome when the session finished sending: `delivering` while the
    /// pump delivers, a final outcome, or `unknown`. Later moves come as `.bolusOutcome` events.
    case started(RemoteBolusLedger.Key, BolusOutcome)
    /// The ledger already holds this request; this is its outcome. Nothing new was sent.
    case alreadyRecorded(BolusOutcome)
    /// Nothing was recorded or sent.
    case notStarted(DeliveryRefusal)
}

public enum DeliveryRefusal: Sendable, Equatable {
    /// The pump isn't connected and ready.
    case notConnected
    /// The connected pump hasn't identified itself as the paired t:slim X2, or can't take a dose.
    case pumpNotTrusted
    /// The ledger won't start a new bolus.
    case blocked(BolusBlock)
    /// The request ID was used before for a different dose.
    case requestIdReused
    /// The request couldn't be saved, so it wasn't started.
    case notRecorded
    /// The dose can't be expressed to the pump.
    case invalidDose
    /// An extended bolus to a pump that isn't offered one (a t:slim): nothing is recorded or sent, whatever
    /// TandemKit's write table would allow.
    case extendedNotOffered
}

/// How a request to cancel ended.
public enum CancelResult: Sendable, Equatable {
    /// The pump confirmed the cancel. How much went in comes with the bolus's outcome.
    case cancelled
    /// The delivery was stopped before InitiateBolus was sent: nothing went in.
    case stoppedBeforeStart
    /// The pump answered that it didn't cancel, usually because the bolus had already finished.
    case notCancelled
    /// The pump has no bolus in progress.
    case noBolus
    case notConnected
    /// The cancel went out with no definite answer. The bolus's outcome still comes from the pump.
    case unconfirmed
}

/// A delivery from its ledger entry to the pump's answer to InitiateBolus.
struct DeliveryInProgress {
    let key: RemoteBolusLedger.Key
    let owner: UUID
    /// When the user (or remote) confirmed it.
    let startedAt: Uptime
    var bolusId: Int?
    /// InitiateBolus has been handed to the queue: from here a cancel has to go to the pump.
    var initiateQueued = false
    var cancelRequested = false
    /// The pump raised bit 31 (bolus permission revoked) after granting this delivery's permission.
    var permissionRevoked = false

    /// Why the delivery stops before InitiateBolus, if it does.
    var stopReason: String? {
        if cancelRequested { return PumpSession.cancelledBeforeStartReason }
        if permissionRevoked { return PumpSession.permissionRevokedReason }
        return nil
    }
}

/// A bolus the pump accepted, followed until the pump reports it done.
struct TrackedBolus {
    let key: RemoteBolusLedger.Key
    let bolusId: Int
    let startedAt: Uptime
    var lastStatusAt: Uptime
    var lastPollAt: Uptime?
    var polling = false
    /// An extended bolus's parts, or `nil` for a bolus all now.
    var extended: Extended?

    struct Extended {
        let nowUnits: Double
        let laterUnits: Double
        let duration: TimeInterval
        /// The pump no longer reports the now part running: only the later part is left, which is polled at
        /// the slower pace.
        var laterOnly = false
    }

    /// The longest the bolus is followed before its outcome is given up as unknown: `limit` past the start,
    /// and an extended bolus's duration on top.
    func trackingLimit(_ limit: TimeInterval) -> TimeInterval { limit + (extended?.duration ?? 0) }
}

extension PumpSession {
    static let cancelledBeforeStartReason = "Cancelled before the bolus was sent to the pump."
    static let permissionRevokedReason = "The pump took back the bolus permission, so nothing was delivered."

    static func iobRoseReason(from before: Double, to now: Double, wording: PumpWording = .ownScreen) -> String {
        let f = { (u: Double) in String(format: "%.2f", u) }
        return "Active insulin rose from \(f(before)) to \(f(now)) U while the bolus was starting, so it wasn't "
            + "started. \(wording.checkLastBolusThenReview)"
    }

    /// Delivers a composed dose: records it, asks the pump for permission, records the bolus ID durably,
    /// sends the BG and carb entries and InitiateBolus, and follows the bolus until the pump reports it
    /// done. Every move is recorded in the ledger before it is emitted as `.bolusOutcome`.
    ///
    /// Only an authenticated reply is definite. A permission or InitiateBolus that went out with no
    /// definite answer is handled by what could have happened: no answer to permission delivered nothing;
    /// no answer to InitiateBolus is an unknown outcome, which blocks new boluses until history settles it.
    public func deliver(_ dose: ComposedDose) async -> DeliveryResult {
        guard state.link.isConnected, identity != nil else { return .notStarted(.notConnected) }
        guard identityTrusted, state.capabilities.canDeliverBolus else { return .notStarted(.pumpNotTrusted) }
        // TandemKit's signed-write table takes an extended InitiateBolus on every model (it is keyed by
        // message, not cargo), so the model's offer is checked here, on this connection's capabilities too.
        if case .extended = dose.request.shape {
            let offered = [state.capabilities, connectionCapabilities].allSatisfy {
                $0.map(GatedPumpWrite.deliverExtendedBolus.hasRequiredCapability) ?? false
            }
            guard offered else { return .notStarted(.extendedNotOffered) }
        }
        // The commands are built once before anything is recorded, so a dose the pump can't be told is
        // refused with nothing sent.
        do { _ = try BolusCommands.make(dose, bolusId: 1, uptime: 0) } catch { return .notStarted(.invalidDose) }

        // One delivery at a time, claimed before the first suspension: another request (the phone and a
        // remote together) can't start alongside, or clear this one's state when it ends, and a cancel
        // made while the request is being recorded is seen.
        guard delivery == nil else { return .notStarted(.blocked(.bolusInProgress)) }
        let key = dose.request.ledgerKey
        let owner = UUID()
        delivery = DeliveryInProgress(key: key, owner: owner, startedAt: uptime())
        defer {
            if delivery?.owner == owner {
                delivery = nil
                if exclusiveOwner == owner { exclusiveOwner = nil }
                resumeQueue()
            }
        }
        let decision: RemoteBolusLedger.Decision
        do {
            decision = try await ledger.begin(
                dose.request, usedIncludedStaleBG: dose.usedIncludedStaleGlucose, now: clock())
        } catch {
            return .notStarted(.notRecorded)
        }
        switch decision {
        case .proceed: break
        case .duplicateInFlight: return .alreadyRecorded(await ledger.ledger.outcome(key) ?? .requested)
        case .replay(let outcome): return .alreadyRecorded(outcome)
        case .conflict: return .notStarted(.requestIdReused)
        case .blocked(let block): return .notStarted(.blocked(block))
        }
        emit(.bolusOutcome(key, .requested))
        exclusiveOwner = owner
        return .started(key, await runDelivery(dose, key: key, owner: owner))
    }

    private func runDelivery(_ dose: ComposedDose, key: RemoteBolusLedger.Key, owner: UUID) async -> BolusOutcome {
        func send(_ message: any TandemMessages.Message, allowing: OperationRisk? = nil) async -> RequestResult {
            await exchange(message, allowing: allowing ?? message.operationRisk, priority: .delivery, owner: owner)
        }

        // The IOB the dose was decided against: the larger of the readings from preparing the dose (a
        // reading older than the IOB window says nothing about now) and the IOB the calculator subtracted.
        // The larger, because right after a bolus one reading can lag, and the two models can differ by a
        // step even when they agree.
        let now = clock()
        func fresh<T>(_ reading: Observed<T>?) -> T? {
            reading.flatMap { $0.isStale(after: freshness.insulinOnBoardStaleAfter, now: now) ? nil : $0.value }
        }
        let iobBeforePermission = [
            fresh(state.insulinOnBoard), fresh(state.bolusCalculator)?.insulinOnBoardUnits, dose.calculatorIOBUnits
        ]
        .compactMap { $0 }.max()
        // The pump checks a signed request against its own clock, so the clock is read first.
        guard case .reply(let firstClock) = await send(TimeSinceResetRequest(), allowing: .read),
            firstClock.message is TimeSinceResetResponse
        else { return await settle(key, .failed("The pump's clock couldn't be read. Nothing was sent.")) }

        if delivery?.cancelRequested == true {
            return await settle(key, .failed(Self.cancelledBeforeStartReason))
        }
        let bolusId: Int
        switch await send(BolusPermissionRequest()) {
        case .reply(let reply):
            guard let permission = reply.message as? BolusPermissionResponse else {
                return await settle(
                    key, .failed("The pump's answer to bolus permission wasn't one. Nothing was delivered."))
            }
            guard permission.granted else {
                return await settle(
                    key,
                    .refused(
                        "The pump refused bolus permission (status \(permission.status), reason \(permission.nackReasonId))."
                    ))
            }
            bolusId = permission.bolusId
        case .pumpError(let error):
            return await settle(key, .refused("The pump refused bolus permission (error \(error.errorCodeId))."))
        case .notSent(let reason):
            return await settle(key, .failed("Bolus permission wasn't sent (\(reason)). Nothing was delivered."))
        case .unknown(let reason):
            // Permission alone delivers nothing: whatever the pump did, no insulin went in.
            return await settle(key, .failed("No answer to bolus permission (\(reason)). Nothing was delivered."))
        }
        delivery?.bolusId = bolusId

        func abandon(_ reason: String) async -> BolusOutcome {
            // Close the permission the pump granted, as Tandem's app does when no bolus follows.
            let release = BolusPermissionReleaseRequest(bolusID: bolusId)
            _ = await send(release)
            return await settle(key, .failed(reason))
        }
        if let reason = delivery?.stopReason { return await abandon(reason) }

        // The dose was sized from an IOB read before permission was asked. A bolus the pump started in
        // between, from its own screen or by Control-IQ, isn't in it. So the calculator snapshot, which
        // carries the pump's IOB, is read again now that the permission is held, as Tandem's app reads it
        // after permission in the recorded bolus 3.
        if let sizedFrom = iobBeforePermission {
            guard case .reply(let reply) = await send(BolusCalcDataSnapshotRequest(), allowing: .read),
                let snapshot = reply.message as? BolusCalcDataSnapshotResponse, snapshot.isAck
            else { return await abandon("The pump's active insulin couldn't be read again. Nothing was delivered.") }
            let iob = Double(snapshot.iob) / 1000
            if iob > sizedFrom + BolusVolume.stepUnits + 1e-9 {
                return await abandon(
                    Self.iobRoseReason(from: sizedFrom, to: iob, wording: PumpWording(state.capabilities)))
            }
        }

        // The durable point: InitiateBolus is sent only once the bolus ID is saved, so a crash after this
        // restarts as unknown, never as "not sent".
        do {
            let accepted = try await ledger.markAccepted(
                key, bolusId: bolusId, pumpKey: record.pairing?.pumpKey, pumpClock: anchor?.pumpTime(at: clock()),
                now: clock())
            guard accepted else { return await abandon("The bolus couldn't be recorded, so it wasn't started.") }
        } catch {
            return await abandon("The bolus couldn't be recorded, so it wasn't started.")
        }
        emit(.bolusOutcome(key, .accepted))

        // Tandem's app reads the clock again after permission, and signs the entries and InitiateBolus
        // with it; the entries carry its seconds since boot.
        guard case .reply(let secondClock) = await send(TimeSinceResetRequest(), allowing: .read),
            let time = secondClock.message as? TimeSinceResetResponse
        else { return await abandon("The pump's clock couldn't be read. Nothing was delivered.") }
        let commands: BolusCommands
        do { commands = try BolusCommands.make(dose, bolusId: bolusId, uptime: time.pumpTimeSinceReset) } catch {
            return await abandon("The dose couldn't be expressed to the pump. Nothing was delivered.")
        }

        // The entries are the pump's record of the BG and carbs; a failed one doesn't stop the bolus.
        let entries: [any TandemMessages.Message] = [
            commands.bgEntry as (any TandemMessages.Message)?, commands.carbEntry
        ]
        .compactMap { $0 }
        for entry in entries where delivery?.stopReason == nil {
            _ = await send(entry)
        }
        if let reason = delivery?.stopReason { return await abandon(reason) }

        // A bolus confirmed long ago (the app was suspended in between) isn't started now: the user may
        // have dosed some other way since. The limit is the remote-request freshness window.
        if let started = delivery?.startedAt, uptime().timeIntervalSince(started) > RemoteRequestFreshness.maxAgeSec {
            return await abandon("Too long passed since the bolus was confirmed, so it wasn't started.")
        }
        // Checking the cancel flag and queuing InitiateBolus happen without a suspension between them, so a
        // cancel either stops it here or is queued after it.
        delivery?.initiateQueued = true
        let previousDelivery = lastDelivery
        lastDelivery = (uptime(), key.peerId)
        switch await send(commands.initiate, allowing: .delivery) {
        case .reply(let reply):
            guard let initiate = reply.message as? InitiateBolusResponse, initiate.bolusId == bolusId else {
                return await settle(key, .unknown)
            }
            guard initiate.accepted else {
                return await settle(
                    key, .refused("The pump refused the bolus (status \(initiate.status), \(initiate.statusTypeId))."))
            }
            // Followed from before the move is recorded, so a drop while it is saved still finds it.
            let now = uptime()
            var extended: TrackedBolus.Extended?
            if case .extended(let nowUnits, let laterUnits, let duration) = dose.request.shape {
                extended = .init(nowUnits: nowUnits, laterUnits: laterUnits, duration: duration)
            }
            tracked = TrackedBolus(key: key, bolusId: bolusId, startedAt: now, lastStatusAt: now, extended: extended)
            return await settle(key, .delivering)
        case .pumpError(let error):
            return await settle(key, .refused("The pump refused the bolus (error \(error.errorCodeId))."))
        case .notSent(let reason):
            lastDelivery = previousDelivery
            return await abandon("The bolus wasn't sent (\(reason)). Nothing was delivered.")
        case .unknown:
            return await settle(key, .unknown)
        }
    }

    // MARK: - Following a delivering bolus

    func deliveryTick(now: Uptime) {
        guard var bolus = tracked else { return }
        // Checked on every tick, not only when a poll ends: a poll can wait behind another silent request
        // (one is on the wire at a time), and the bolus mustn't stay "delivering" past the silence.
        if statusWentSilent(bolus, now: now) {
            tracked = nil
            Task { await self.settle(bolus.key, .unknown) }
            return
        }
        guard !bolus.polling else { return }
        // An extended bolus's later part runs for hours: polled at its own, slower pace.
        let interval = bolus.extended?.laterOnly == true ? config.extendedPollInterval : config.deliveryPollInterval
        if bolus.lastPollAt.map({ now.timeIntervalSince($0) < interval }) ?? false { return }
        bolus.lastPollAt = now
        bolus.polling = true
        tracked = bolus
        Task { await self.pollTrackedBolus(bolus.key) }
    }

    /// The bolus has gone `deliveryStatusSilence` with no status answer, and the pump can't still answer a
    /// poll of its own: none is out, or the one out is still waiting in the queue. A poll on the wire gets its
    /// whole deadline, so a slow answer after one lost reply still counts.
    private func statusWentSilent(_ bolus: TrackedBolus, now: Uptime) -> Bool {
        guard now.timeIntervalSince(bolus.lastStatusAt) > config.deliveryStatusSilence else { return false }
        return !bolus.polling
            || queue.contains {
                $0.priority == .delivery
                    && ($0.message is CurrentBolusStatusRequest || $0.message is ExtendedBolusStatusRequest)
            }
    }

    private func pollTrackedBolus(_ key: RemoteBolusLedger.Key) async {
        let result = await exchange(CurrentBolusStatusRequest(), priority: .delivery)
        // The bolus may have been given up on while this poll waited; its reply then says nothing about
        // any bolus followed since.
        guard var bolus = tracked, bolus.key == key else { return }
        bolus.polling = false
        let now = uptime()
        guard case .reply(let reply) = result, let status = reply.message as? CurrentBolusStatusResponse else {
            tracked = bolus
            if statusWentSilent(bolus, now: now) {
                tracked = nil
                await settle(bolus.key, .unknown)
            }
            return
        }
        bolus.lastStatusAt = now
        tracked = bolus
        let overLimit = now.timeIntervalSince(bolus.startedAt) > bolus.trackingLimit(config.deliveryTrackingLimit)
        if status.isActive, status.bolusId == bolus.bolusId {
            if overLimit {
                tracked = nil
                await settle(bolus.key, .unknown)
            }
            return
        }
        if bolus.extended != nil {
            // Still polling until the later part's read is answered, so no second poll starts meanwhile.
            tracked?.polling = true
            await followLaterPart(bolus, overLimit: overLimit)
            return
        }
        // The pump no longer reports this bolus active: it finished, was cancelled or stopped.
        tracked = nil
        await settleFinished(bolus)
    }

    /// An extended bolus whose now part the pump no longer reports running: its later part is followed by
    /// ExtendedBolusStatus, as Tandem's Mobi app follows it, until that no longer names it either. An answer
    /// that isn't one leaves it to the silence check, as for the now part.
    private func followLaterPart(_ bolus: TrackedBolus, overLimit: Bool) async {
        let result = await exchange(ExtendedBolusStatusRequest(), priority: .delivery)
        guard var current = tracked, current.key == bolus.key else { return }
        current.polling = false
        tracked = current
        guard case .reply(let reply) = result, let status = reply.message as? ExtendedBolusStatusResponse else {
            if statusWentSilent(current, now: uptime()) {
                tracked = nil
                await settle(current.key, .unknown)
            }
            return
        }
        current.lastStatusAt = uptime()
        if Self.extendedRunning(status, bolusId: bolus.bolusId) {
            current.extended?.laterOnly = true
            tracked = current
            if overLimit {
                tracked = nil
                await settle(current.key, .unknown)
            }
            return
        }
        tracked = nil
        await settleFinished(current)
    }

    /// Whether an ExtendedBolusStatus reply says `bolusId`'s later part still runs: a status other than 0
    /// naming it. Which non-zero statuses a Mobi sends isn't on record, so any counts as running, and the
    /// bolus is followed on (UNVERIFIED-GUESSES).
    static func extendedRunning(_ status: ExtendedBolusStatusResponse, bolusId: Int) -> Bool {
        status.cargo.count >= ExtendedBolusStatusResponse.props.size && status.bolusStatus != 0
            && status.bolusId == bolusId
    }

    /// How much went in, from the pump's last-bolus record, or from history when that read isn't
    /// available (one pump answers it with op-77) or names a different bolus. With neither, the outcome
    /// is unknown and history settles it later.
    private func settleFinished(_ bolus: TrackedBolus) async {
        if let extended = bolus.extended {
            // Both halves of the pump's last-bolus record must name it as finished; history's records split
            // it in two, and neither half alone is the bolus, so with no record it stays unknown.
            if let delivered = await lastExtendedBolusDelivered(bolus.bolusId, nowUnits: extended.nowUnits) {
                await settle(bolus.key, .delivered(delivered))
            } else {
                await settle(bolus.key, .unknown)
            }
            return
        }
        if let delivered = await lastBolusDelivered(bolus.bolusId) {
            await settle(bolus.key, .delivered(delivered))
            return
        }
        // Only a record no older than this bolus's acceptance is its record: an older one with the same ID and
        // amount is another bolus.
        if let entry = await ledger.ledger.entry(bolus.key), let earliest = earliestRecordTime(for: entry),
            case .completed(let record) = await searchHistory(
                for: bolus.bolusId, acceptedAt: nil, notBefore: earliest)
        {
            await settle(bolus.key, .delivered(record.deliveredUnits))
            return
        }
        await settle(bolus.key, .unknown)
    }

    /// The units the pump's last-bolus record says went in for `bolusId`, in the form the pump's capabilities
    /// name (none before its API version is known: history settles it). `nil` when the record doesn't
    /// settle it.
    private func lastBolusDelivered(_ bolusId: Int) async -> Double? {
        guard let form = connectionCapabilities?.lastBolusForm else { return nil }
        if form == .c {
            // Sent by t:connect's table, not bench evidence; a pump that refused it before is asked as a probe.
            // Only a finished record naming this bolus: one still stopping may not have its final amount, and
            // status 0 is no record at all.
            let read = LastBolusStatusV3Request()
            guard case .reply(let reply) = await exchange(read, priority: isSuspected(read) ? .probe : .delivery),
                let last = reply.message as? LastBolusStatusV3Response, last.standardBolusStatus == .finished,
                last.standardBolusId == bolusId
            else { return nil }
            return Double(last.standardBolusDeliveredVolume) / 1000
        }
        // An untested B read here would be a probe, and its op-77 can drop the link: history settles it. A
        // reply is used only when its first byte marks it valid (1); any other value says nothing about what
        // went in, whatever bolus ID it carries.
        guard !isUntested(LastBolusStatusV2Request()),
            case .reply(let reply) = await exchange(LastBolusStatusV2Request(), priority: .delivery),
            let last = reply.message as? LastBolusStatusV2Response, last.isValid, last.bolusId == bolusId
        else { return nil }
        return last.deliveredUnits
    }

    /// The units an extended bolus delivered, from LastBolusStatus C: its extended half finished and naming
    /// it, and, when it had a now part, its standard half too. `nil` when the record doesn't settle it.
    private func lastExtendedBolusDelivered(_ bolusId: Int, nowUnits: Double) async -> Double? {
        guard connectionCapabilities?.lastBolusForm == .c else { return nil }
        let read = LastBolusStatusV3Request()
        guard case .reply(let reply) = await exchange(read, priority: isSuspected(read) ? .probe : .delivery),
            let last = reply.message as? LastBolusStatusV3Response,
            LastBolusStatusV3Response.BolusStatus(rawValue: last.extendedBolusStatusId) == .finished,
            last.extendedBolusId == bolusId
        else { return nil }
        var delivered = Double(last.extendedBolusDeliveredVolume) / 1000
        if nowUnits > 0 {
            guard last.standardBolusStatus == .finished, last.standardBolusId == bolusId else { return nil }
            delivered += Double(last.standardBolusDeliveredVolume) / 1000
        }
        return delivered
    }

    /// The link dropped: a bolus being followed can no longer be, and its outcome is unknown until
    /// history settles it on the next connection.
    func deliveryLinkDropped() {
        guard let bolus = tracked else { return }
        tracked = nil
        Task { await self.settle(bolus.key, .unknown) }
    }

    // MARK: - Cancel

    /// Cancels the bolus in progress. Never blocked by any setting or gate: it reaches the pump ahead of
    /// everything else, except an InitiateBolus already queued, which it follows so it can't arrive first.
    /// One request is on the wire at a time, so it waits for the request ahead of it to be answered, up to
    /// `requestDeadline` when the pump is silent; from then until the cancel ends, no routine read goes (a
    /// delivery's own steps and a followed bolus's status reads still do).
    ///
    /// Like Mobi, it cancels by the bolus it already knows: the one it is following or delivering, or else
    /// the one this connection's latest bolus status reported active. Only with none of those does it ask
    /// the pump first.
    public func cancelBolus() async -> CancelResult { await cancelBolus(onlyIf: nil).result }

    /// `cancelBolus()`, also naming the bolus it cancelled by (`nil` when it sent no cancel).
    ///
    /// - Parameter expected: a retry's bolus, as the first try named it. When the bolus found now is another
    ///   (that one ended and a newer one started), nothing is sent and the answer is `.noBolus`: an old tap
    ///   never stops a newer bolus.
    public func cancelBolus(onlyIf expected: Int?) async -> (result: CancelResult, bolusId: Int?) {
        var named: Int?
        let result = await runCancel(onlyIf: expected, naming: &named)
        return (result, named)
    }

    private func runCancel(onlyIf expected: Int?, naming named: inout Int?) async -> CancelResult {
        if var d = delivery, !d.initiateQueued {
            if let expected, d.bolusId != expected { return .noBolus }
            d.cancelRequested = true
            delivery = d
            return .stoppedBeforeStart
        }
        guard state.link.isConnected else { return .notConnected }
        // Between the cancel's own requests the wire stays free for it: a routine read that went out in
        // between could hold the cancel for that read's whole deadline.
        cancelsUnderWay += 1
        defer {
            cancelsUnderWay -= 1
            resumeQueue()
        }
        let owner = delivery?.owner
        let priority: Priority = owner == nil ? .cancel : .delivery
        var bolusId = tracked?.bolusId ?? delivery?.bolusId
        // Whether the pump was just seen delivering this ID: the bolus followed, this delivery's own, or the
        // pump's answer below. Otherwise (the last routine status read, or the ledger) it may be a bolus that
        // has ended, so a "not cancelled" can't say the bolus in progress finished.
        var confirmedActive = bolusId != nil
        bolusId = bolusId ?? activeBolusThisConnection
        if bolusId == nil {
            // Ask the pump which bolus it is delivering. "No bolus" is said only on its answer; if it can't
            // be asked, the newest bolus that may still be delivering is cancelled by its recorded ID.
            let result = await exchange(CurrentBolusStatusRequest(), priority: .cancel)
            if case .reply(let reply) = result, let status = reply.message as? CurrentBolusStatusResponse {
                if status.isActive {
                    bolusId = status.bolusId
                } else if let extended = await runningExtendedBolus() {
                    // An extended bolus's later part, which the bolus status doesn't name: no longer followed
                    // after a drop, and on a pump with no screen nothing else can stop it.
                    bolusId = extended
                } else {
                    return .noBolus
                }
                confirmedActive = true
            } else {
                // One the user confirmed on the pump is settled as far as the phone goes: not a bolus to cancel.
                bolusId = await ledger.ledger.allEntries.last {
                    $0.bolusId != nil
                        && ($0.outcome == .accepted || $0.outcome == .delivering
                            || ($0.outcome.isUnknown && $0.confirmedOnPumpAt == nil))
                }?.bolusId
                guard bolusId != nil else { return state.link.isConnected ? .unconfirmed : .notConnected }
            }
        }
        guard let bolusId else { return .noBolus }
        if let expected, bolusId != expected { return .noBolus }
        named = bolusId
        let request = CancelBolusRequest(bolusId: bolusId)
        let result = await exchange(request, allowing: request.operationRisk, priority: priority, owner: owner)
        tracked?.lastPollAt = nil
        switch result {
        case .reply(let reply):
            if (reply.message as? CancelBolusResponse)?.wasCancelled == true { return .cancelled }
            // A refusal for an ID not just seen active may be for a bolus that ended, while another goes on.
            return confirmedActive ? .notCancelled : .unconfirmed
        case .pumpError:
            // The pump didn't take the request, which says nothing about the bolus: it may still be
            // delivering, so the user is told to check the pump and cancel there.
            return .unconfirmed
        case .notSent:
            return .notConnected
        case .unknown:
            return .unconfirmed
        }
    }

    /// The bolus whose extended later part the pump reports running, on a pump that takes extended boluses;
    /// `nil` otherwise, when it can't say, or when it names a bolus of the ledger's that is past its own times
    /// (`extendedMayStillRun`): a cancel isn't aimed at a status no longer believed.
    private func runningExtendedBolus() async -> Int? {
        guard connectionCapabilities?.supportsExtendedBolus == true,
            case .reply(let reply) = await exchange(ExtendedBolusStatusRequest(), priority: .cancel),
            let status = reply.message as? ExtendedBolusStatusResponse, status.bolusId > 0,
            Self.extendedRunning(status, bolusId: status.bolusId)
        else { return nil }
        if let entry = await ledger.ledger.allEntries.last(where: { $0.bolusId == status.bolusId }),
            case .extended = entry.request.shape, !extendedMayStillRun(entry)
        {
            return nil
        }
        return status.bolusId
    }

    // MARK: - Unsaved outcomes

    /// An outcome the ledger couldn't save blocks new boluses until a save succeeds. Saving it again on a
    /// timer lifts the block once storage recovers (a full disk, say), rather than leaving the user stuck
    /// until the app relaunches. This includes an outcome whose save failed at launch.
    func ledgerSaveTick(now: Uptime) {
        guard !savingLedger, nextLedgerSaveAt.map({ now >= $0 }) ?? true else { return }
        nextLedgerSaveAt = now.addingTimeInterval(config.ledgerSaveRetry)
        savingLedger = true
        Task { await self.saveUnsavedOutcomes() }
    }

    func saveUnsavedOutcomes() async {
        defer { savingLedger = false }
        guard await ledger.hasUnsavedOutcome else { return }
        do {
            try await ledger.retrySave()
            ledgerSaveFailing = false
            emit(.bolusOutcomesSaved)
        } catch {
            guard !ledgerSaveFailing else { return }
            ledgerSaveFailing = true
            sessionLog.error("bolus outcome still not saved: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Ledger moves

    enum LedgerMove {
        case failed(String)
        case refused(String)
        case delivering
        case delivered(Double)
        case unknown
        /// The pump's records (its history, or on a pump with no screen its last-bolus record) give the amount.
        case deliveredFromHistory(Double, pumpKey: String)
        case absentFromHistory(pumpKey: String)
        /// The pump's status records show the bolus never started (`settleFromPumpRecords`).
        case neverStarted(pumpKey: String)
    }

    /// Records a move and emits the outcome it left. A move the ledger couldn't save is still the truth
    /// and stays in memory, where it blocks new boluses until a save succeeds.
    @discardableResult
    func settle(_ key: RemoteBolusLedger.Key, _ move: LedgerMove) async -> BolusOutcome {
        let now = clock()
        do {
            switch move {
            case .failed(let reason): try await ledger.markFailed(key, reason: reason, now: now)
            case .refused(let reason): try await ledger.markRefused(key, reason: reason, now: now)
            case .delivering: try await ledger.markDelivering(key, now: now)
            case .delivered(let units): try await ledger.markDelivered(key, units: units, now: now)
            case .unknown: try await ledger.markUnknown(key, now: now)
            case .deliveredFromHistory(let units, let pumpKey):
                try await ledger.markDeliveredFromHistory(key, units: units, historyPumpKey: pumpKey, now: now)
            case .absentFromHistory(let pumpKey):
                try await ledger.markAbsentFromHistory(key, historyPumpKey: pumpKey, now: now)
            case .neverStarted(let pumpKey):
                try await ledger.markNeverStarted(key, pumpKey: pumpKey, now: now)
            }
        } catch {
            sessionLog.error("bolus outcome not saved: \(String(describing: error), privacy: .public)")
        }
        let outcome = await ledger.ledger.outcome(key) ?? .requested
        emit(.bolusOutcome(key, outcome))
        // An outcome that just became unknown is searched for soon, not at the next routine sync; on a pump with
        // no screen, whose records are asked first, at once.
        if outcome.isUnknown {
            let atOnce = connectionCapabilities?.unknownOutcome == .pumpRecordsThenClearInApp
            scheduleReconcile(at: uptime().addingTimeInterval(atOnce ? 0 : config.reconcileWhileDelivering))
        }
        return outcome
    }
}
