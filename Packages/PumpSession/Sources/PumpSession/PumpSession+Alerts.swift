import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// Asks the pump to dismiss one of its notifications (DismissNotification, op-184). Only an
    /// authenticated "cleared" lets a remote stop showing the alert. A pump that doesn't support remote
    /// dismissal, or a notification it marks not dismissable (a malfunction), gets nothing sent and says
    /// so. The pump's alerts are read again soon after either way.
    ///
    /// - Parameter wait: how long a clear asked for before the pump is reachable (a notification's Clear
    ///   that launched the app) waits for it: connected, identified and its alerts read, so the clear is
    ///   judged, and a remote-clear trial recorded, exactly as from the app. Past it, the clear goes the
    ///   same way it would have at once: `.unconfirmed` with no link, and `.unconfirmed` with nothing sent
    ///   while this connection hasn't read its kind (the list kept from an earlier one says nothing now).
    public func dismiss(_ alert: PumpAlert, waitingForLinkUpTo wait: TimeInterval = 0) async -> DismissOutcome {
        var outcome = DismissOutcome.unconfirmed
        if wait > 0 { await waitForReachablePump(for: alert.kind, until: uptime().addingTimeInterval(wait)) }
        if wait <= 0 || pumpReachable(for: alert.kind) || !state.link.isConnected { outcome = await sendDismiss(alert) }
        due[.alerts] = uptime()
        emit(.alertDismissed(alert, outcome))
        return outcome
    }

    /// Connected, identified, and `kind`'s alerts read on this connection: a list kept from an earlier
    /// connection says nothing about what the pump shows now.
    func pumpReachable(for kind: PumpAlertKind) -> Bool {
        state.link.isConnected && identity != nil && alertKindsReadThisConnection.contains(kind)
    }

    private func waitForReachablePump(for kind: PumpAlertKind, until deadline: Uptime) async {
        guard !pumpReachable(for: kind), uptime() < deadline else { return }
        await withCheckedContinuation { linkWaiters.append((kind, deadline, $0)) }
    }

    /// Lets the waiting clears go once the pump is reachable or their deadline has passed (`all`: the
    /// session is stopping).
    func resumeLinkWaiters(all: Bool = false) {
        // Run from the same places: the link coming up (identified), each tick, and the session stopping.
        resumeReconnectWaiters(all: all)
        guard !linkWaiters.isEmpty else { return }
        let now = uptime()
        let goes = { (waiter: LinkWaiter) in
            all || now >= waiter.deadline || self.pumpReachable(for: waiter.kind)
        }
        let (go, stay) = (linkWaiters.filter(goes), linkWaiters.filter { !goes($0) })
        linkWaiters = stay
        for waiter in go { waiter.continuation.resume() }
    }

    private func sendDismiss(_ alert: PumpAlert) async -> DismissOutcome {
        // The alert as the session holds it now: its remoteClear may have changed since the caller read it.
        let current = state.alerts?.value.first { $0.kind == alert.kind && $0.id == alert.id && !$0.isMalfunction }
        guard !alert.isMalfunction, (current ?? alert).remoteClear != .unavailable else { return .unsupported }
        guard state.link.isConnected else { return .unconfirmed }
        guard let kind = NotificationKind(rawValue: alert.kind.rawValue) else { return .unsupported }
        // An ID TandemKit can't send (outside a u32; it returns nil from 0.23.0) can't be cleared remotely, and
        // nothing goes to the pump for it.
        let built: DismissNotificationRequest? = DismissNotificationRequest(kind: kind, notificationId: alert.id)
        guard let request = built else { return .unsupported }
        // A signed request is checked against the pump's clock, so it is read first.
        _ = await exchange(TimeSinceResetRequest(), priority: .user)
        switch await exchange(request, allowing: request.operationRisk, priority: .user) {
        case .reply(let reply):
            guard (reply.message as? DismissNotificationResponse)?.status == 0 else { return .refused }
            // A pump with no screen of its own shows an alert as cleared only once it says so: its kind is read
            // again, and the alert is cleared only if that read no longer lists it.
            if connectionCapabilities?.acknowledgesAlertsOnDismiss == true { return await acknowledgementCheck(alert) }
            // Only an alert the session holds showing can be a trial: one it no longer holds may have been
            // cleared on the pump, and its absence after the clear would say nothing.
            guard alertLists.classClears == nil, current != nil else { return .cleared }
            return await trialCheck(alert)
        case .pumpError(let error):
            // BAD_OPCODE says the pump has no such command; the undefined code (0) says nothing definite. A
            // pump with no such command can't clear remotely, so this unit isn't offered the trial again: on a
            // t:slim each refused write also drops the link.
            if error.isBadOpcode {
                if alertLists.classClears == nil { recordRemoteClearTrial(.doesNotClear) }
                return .unsupported
            }
            return error.errorCodeId == 0 ? .unconfirmed : .refused
        case .notSent(let reason):
            switch reason {
            case .unsupported, .signedWriteNotAllowed, .identityUnknown, .characteristicUnavailable: return .unsupported
            default: return .unconfirmed
            }
        case .unknown:
            return .unconfirmed
        }
    }

    /// Acknowledges a malfunction to a pump with no screen of its own, as Tandem's Mobi app does from its
    /// malfunction screen's Dismiss: the acknowledgement names the malfunction the pump's HighestAAM names
    /// (`DismissNotificationRequest(acknowledging:)`), read fresh here. Nothing is sent when HighestAAM names no
    /// malfunction it can acknowledge, or names one other than `alert`: the user acknowledges the malfunction
    /// they were shown, never another. The malfunction stays (it stops the pump for good); it counts as
    /// acknowledged only once a read of the pump's unacknowledged malfunctions no longer has its bit.
    /// No real Mobi is on record taking this acknowledgement.
    public func acknowledgeMalfunction(_ alert: PumpAlert) async -> DismissOutcome {
        let outcome = await sendMalfunctionAcknowledgement(alert)
        due[.alerts] = uptime()
        emit(.alertDismissed(alert, outcome))
        return outcome
    }

    private func sendMalfunctionAcknowledgement(_ alert: PumpAlert) async -> DismissOutcome {
        guard alert.isMalfunction, connectionCapabilities?.acknowledgesAlertsOnDismiss == true else {
            return .unsupported
        }
        guard state.link.isConnected else { return .unconfirmed }
        guard case .reply(let reply) = await exchange(HighestAamRequest(), priority: .user),
            let highest = reply.message as? HighestAamResponse
        else { return .unconfirmed }
        guard let request = DismissNotificationRequest(acknowledging: highest), request.notificationId == alert.id
        else { return .unsupported }
        // A signed request is checked against the pump's clock, so it is read first.
        _ = await exchange(TimeSinceResetRequest(), priority: .user)
        switch await exchange(request, allowing: request.operationRisk, priority: .user) {
        case .reply(let reply):
            guard (reply.message as? DismissNotificationResponse)?.status == 0 else { return .refused }
            let read = ActiveAamBitsRequest(aamType: .malfunction)
            guard case .reply(let bits) = await exchange(read, priority: .user),
                let active = bits.message as? ActiveAamBitsResponse, active.cargo.count >= 17
            else { return .unconfirmed }
            return active.unacknowledgedBitmask & (1 << UInt64(alert.id)) == 0 ? .cleared : .notCleared
        case .pumpError(let error):
            return error.errorCodeId == 0 ? .unconfirmed : .refused
        case .notSent(let reason):
            switch reason {
            case .unsupported, .signedWriteNotAllowed, .identityUnknown, .characteristicUnavailable: return .unsupported
            default: return .unconfirmed
            }
        case .unknown:
            return .unconfirmed
        }
    }

    /// The pump took the acknowledgement of `alert`. The read of its kind that follows says whether it's
    /// gone: only then is it cleared. Still listed (the pump kept it, or its condition raised it again) is
    /// "not cleared", and the user may dismiss it again. A read that doesn't come back says nothing yet, so
    /// the alert isn't shown as cleared; the reads that follow the dismiss decide what the app shows.
    private func acknowledgementCheck(_ alert: PumpAlert) async -> DismissOutcome {
        guard case .reply = await exchange(Self.statusRead(for: alert.kind), priority: .user) else {
            return .unconfirmed
        }
        return isShowing(alert.kind, alert.id) ? .notCleared : .cleared
    }

    /// Sets each alert's `remoteClear` from what's known for this pump's class and unit. A pump that is
    /// acknowledged on Dismiss (one with no screen of its own) takes every clear it can be sent, so nothing
    /// is left to a trial.
    func refreshRemoteClear() {
        alertLists.classClears = identity.flatMap { id in
            if connectionCapabilities?.acknowledgesAlertsOnDismiss == true { return .clears }
            guard let model = id.model, let api = id.apiVersion else { return nil }
            return config.remoteClearClasses[PumpClass(model: model, apiVersion: api)]
        }
        alertLists.unitClears = identity?.unit.flatMap { record.remoteClearTrials[$0] }
        guard let current = state.alerts else { return }
        let merged = alertLists.merged
        guard merged != current.value else { return }
        state.alerts = Observed(
            merged, measuredAt: current.measuredAt, receivedAt: current.receivedAt, source: current.source)
        emitReadings([.alerts])
    }

    // MARK: - The remote-clear trial
    //
    // While the pump's class has no answer in `RemoteClearing.knownClasses`, the phone may try one clear
    // (an alert's `remoteClear` is `.tryable`) and the reads that follow decide it for the unit. Once the
    // bench settles the class, its row replaces all of this: `remoteClearTrialResult`, `trialCheck`,
    // `pendingTrial` and `settleRemoteClearTrial`, `PumpSessionRecord.remoteClearTrials`,
    // `DismissOutcome.notCleared` and `RemoteClear.tryable` go, with their tests.

    /// This unit's trial result, on this firmware; `nil` until a clear has been tried and checked.
    public var remoteClearTrialResult: RemoteClearEvidence? {
        guard let unit = identity?.unit else { return nil }
        return record.remoteClearTrials[unit]
    }

    /// The pump said it cleared `alert`. The read of its kind that follows says whether it did: gone, this unit
    /// acts on a remote clear. Still showing isn't recorded yet, because a pump may drop the alert a moment
    /// after answering: a read of the kind at least `trialSettle` later decides it. The user is told
    /// now that it isn't cleared. A read that doesn't come back leaves the pump's word and records nothing.
    private func trialCheck(_ alert: PumpAlert) async -> DismissOutcome {
        guard case .reply = await exchange(Self.statusRead(for: alert.kind), priority: .user) else { return .cleared }
        guard isShowing(alert.kind, alert.id) else {
            recordRemoteClearTrial(.clears)
            return .cleared
        }
        if let unit = identity?.unit {
            // One the pump keeps raises no new notice, and the read with the status can be minutes off: the
            // alerts are read again once the settle has passed (`schedule`).
            pendingTrial = PendingRemoteClearTrial(
                unit: unit, kind: alert.kind, id: alert.id, decideAfter: uptime().addingTimeInterval(Self.trialSettle))
        }
        return .notCleared
    }

    /// How long after a clear an alert still showing counts as one the pump didn't clear.
    static let trialSettle: TimeInterval = 5

    /// Decides a pending trial from a read of its kind once the settle has passed. Still showing: this unit
    /// doesn't act on a remote clear. Gone by then may be the pump acting late or the user clearing it on the
    /// pump, so nothing is recorded and the phone may try again.
    func settleRemoteClearTrial(after message: any TandemMessages.Message, now: Uptime) {
        guard let pending = pendingTrial, now >= pending.decideAfter, Self.statusKind(of: message) == pending.kind
        else { return }
        pendingTrial = nil
        guard identity?.unit == pending.unit, isShowing(pending.kind, pending.id) else { return }
        recordRemoteClearTrial(.doesNotClear)
    }

    private func isShowing(_ kind: PumpAlertKind, _ id: Int) -> Bool {
        (state.alerts?.value ?? []).contains { $0.kind == kind && $0.id == id && !$0.isMalfunction }
    }

    private func recordRemoteClearTrial(_ evidence: RemoteClearEvidence) {
        guard let unit = identity?.unit else { return }
        record.remoteClearTrials[unit] = evidence
        saveRecord()
        refreshRemoteClear()
    }

    static func statusKind(of message: any TandemMessages.Message) -> PumpAlertKind? {
        switch message {
        case is AlertStatusResponse: return .alert
        case is AlarmStatusResponse: return .alarm
        case is ReminderStatusResponse: return .reminder
        case is CGMAlertStatusResponse: return .cgmAlert
        default: return nil
        }
    }

    static func statusRead(for kind: PumpAlertKind) -> any TandemMessages.Message {
        switch kind {
        case .alert: return AlertStatusRequest()
        case .alarm: return AlarmStatusRequest()
        case .reminder: return ReminderStatusRequest()
        case .cgmAlert: return CGMAlertStatusRequest()
        }
    }
}

/// A trial clear whose alert was still showing right after it.
struct PendingRemoteClearTrial: Sendable, Equatable {
    let unit: PumpUnit
    let kind: PumpAlertKind
    let id: Int
    let decideAfter: Uptime
}
