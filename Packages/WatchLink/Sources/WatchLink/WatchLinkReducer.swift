import Foundation
import RemoteProtocol

/// The phone's link to the watch as a pure function: state and an input in, the new state and effects out.
/// All link state lives in `WatchLinkState`; the driver only performs effects and keeps the one timer the
/// next deadline asks for.
///
/// Every retry is bounded. A message gets `maxAttempts` tries with growing waits between them and is then
/// dropped; whatever the watch still needs it asks for again, because its poll names its config revision and
/// the bolus request it's waiting on. So nothing is retried forever and nothing waits behind a message that
/// can't be delivered.
///
/// A new alert travels in the status, ahead of routine traffic: before the config, past a backoff once, and past
/// a stalled send's hold while no send with it may still be with the SDK and few sends may be. A bolus outcome or
/// another result waiting then goes first, and none waits longer because the alert went.
public enum WatchLinkReducer {
    public static func reduce(
        _ state: inout WatchLinkState, _ input: WatchLinkInput, now: LinkSeconds, jitter: Double = 0,
        epoch: Int? = nil, configuration: WatchLinkConfiguration = .init()
    ) -> [WatchLinkEffect] {
        var step = Step(configuration: configuration, now: now, jitter: jitter, epoch: epoch)
        let wasReady = state.isReady
        // A completion or progress report for the send in flight is evidence about that send, so it's applied
        // before any overdue watchdog: after a suspension both arrive together, and the send did complete.
        if case .sendCompleted(let send, _) = input, send == state.inFlight?.send {
            step.apply(input, to: &state)
            step.catchUp(&state)
        } else if case .sendProgress(let send) = input, send == state.inFlight?.send {
            step.apply(input, to: &state)
            step.catchUp(&state)
        } else {
            step.catchUp(&state)
            step.apply(input, to: &state)
        }
        if !wasReady && state.isReady { step.becameReady(&state) }
        step.probeIfDue(&state)
        step.pump(&state)
        state.derivePhase(
            now: now, reason: step.reason ?? Self.describe(input), limit: configuration.transitionLogLimit)
        return step.effects
    }

    /// When the link next needs a `.tick`, if ever.
    public static func nextDeadline(_ state: WatchLinkState, configuration: WatchLinkConfiguration = .init())
        -> LinkSeconds?
    {
        var deadlines: [LinkSeconds] = []
        if let f = state.inFlight {
            deadlines.append(
                min(f.lastProgressAt + configuration.noProgressTimeout, f.startedAt + configuration.hardCeiling))
        }
        if let until = state.backoffUntil { deadlines.append(until) }
        if let until = state.stalledHoldUntil { deadlines.append(until) }
        if let until = state.alertHoldUntil { deadlines.append(until) }
        if let at = probeTime(state, configuration: configuration) { deadlines.append(at) }
        // What waits only for its own time. Behind anything else, that is looked at when the other wait ends.
        if state.isReady, !state.peerIsLegacy, state.inFlight == nil, state.backoffUntil == nil,
            state.stalledHoldUntil == nil, state.alertHoldUntil == nil
        {
            deadlines += [.status, .history].compactMap { heldUntil($0, state, configuration: configuration) }
        }
        return deadlines.min()
    }

    /// When an item that is due may go, if it has a time of its own to wait for; the time may have passed.
    static func heldUntil(_ item: OutboxItem, _ state: WatchLinkState, configuration: WatchLinkConfiguration)
        -> LinkSeconds?
    {
        guard let pending = state.due[item] else { return nil }
        switch item {
        case .history
        where configuration.historySettles > 0
            && (state.history?.points.count ?? 0) > configuration.smallHistory:
            let settled = state.readySince + configuration.historySettles
            return state.historyWantedAt.map { min(settled, $0 + configuration.historyWaitsAtMost) } ?? settled
        case .status where pending.isRoutine && configuration.routineStatusSpacing > 0:
            return state.statusSentAt.map { $0 + configuration.routineStatusSpacing }
        default: return nil
        }
    }

    /// The items waiting, in the order they'll be sent: results first (a bolus outcome mustn't wait behind a
    /// status), then replies to other versions, then config before the status that names its revision, unless the
    /// status brings a new alert: the watch asks for a config it lacks, but can't ask for an alert.
    static func order(_ state: WatchLinkState, configuration: WatchLinkConfiguration) -> [OutboxItem] {
        var items = state.resultOrder
        items += state.legacyOrder.map { .legacyReply($0) }
        items.append(.incompatible)
        if !state.peerIsLegacy {
            items +=
                state.alertsOnTheirWay(configuration).isEmpty
                ? [.config, .status, .history] : [.status, .config, .history]
        }
        return items.filter { state.due[$0] != nil }
    }

    /// When the next probe goes out, or the outstanding one is given up on; `nil` when no probe is wanted.
    /// A probe is wanted while the watch is connected but not yet shown ready: at once, again 20 s later
    /// if unanswered, then every 60 s. A watch shown not to have the app is probed again only after a
    /// reconnect or a return to the foreground; otherwise a watch without the app would be probed forever.
    static func probeTime(_ state: WatchLinkState, configuration: WatchLinkConfiguration) -> LinkSeconds? {
        guard state.paired, state.device == .connected else { return nil }
        if state.probeOutstanding { return state.nextProbeAt }
        let unknown = !state.shownReady && state.appInstalled != false
        let askedAgain = state.appInstalled == false && state.probeRequested
        guard unknown || askedAgain else { return nil }
        return state.nextProbeAt ?? -.infinity
    }

    static func describe(_ input: WatchLinkInput) -> String {
        switch input {
        case .paired(let p): return p ? "paired" : "unpaired"
        case .deviceStatus(let s): return "device \(s.rawValue)"
        case .characteristicsDiscovered: return "characteristics discovered"
        case .appStatus(let installed, _): return "app status \(installed.map { "\($0)" } ?? "unknown")"
        case .sendProgress: return "send progress"
        case .sendCompleted(_, let r): return "send completed \(r)"
        case .received: return "received"
        case .receivedUnreadable: return "received unreadable"
        case .appActive(let a): return a ? "app active" : "app inactive"
        case .setConfig: return "config set"
        case .setStatus: return "status set"
        case .alertsRaised: return "alerts raised"
        case .setHistory: return "history set"
        case .sendResult: return "result queued"
        case .tick: return "tick"
        }
    }
}

/// One reduction. Kept as a value with the state passed in, so nothing reads the state while it's being
/// changed.
private struct Step {
    let configuration: WatchLinkConfiguration
    let now: LinkSeconds
    let jitter: Double
    /// The wall clock now, epoch seconds: a status or history goes out stamped with it.
    let epoch: Int?
    var effects: [WatchLinkEffect] = []
    /// Why the phase changed, when something more specific than the input explains it.
    var reason: String?

    init(configuration: WatchLinkConfiguration, now: LinkSeconds, jitter: Double, epoch: Int?) {
        self.configuration = configuration
        self.now = now
        self.jitter = jitter
        self.epoch = epoch
    }

    // MARK: Timers

    /// Deadlines that passed while nothing was running (timers don't fire while the app is suspended).
    mutating func catchUp(_ state: inout WatchLinkState) {
        if let f = state.inFlight,
            now - f.lastProgressAt >= configuration.noProgressTimeout || now - f.startedAt >= configuration.hardCeiling
        {
            stall(&state)
        }
        if let until = state.backoffUntil, now >= until { state.backoffUntil = nil }
        if let until = state.stalledHoldUntil, now >= until { state.stalledHoldUntil = nil }
        if let until = state.alertHoldUntil, now >= until { state.alertHoldUntil = nil }
        if state.probeOutstanding, let at = state.nextProbeAt, now >= at {
            // The transport never answered the probe. Count it; the next one is due now.
            state.probeOutstanding = false
            state.probesWithoutAnswer += 1
        }
    }

    // MARK: Inputs

    mutating func apply(_ input: WatchLinkInput, to state: inout WatchLinkState) {
        switch input {
        case .paired(let paired):
            state.paired = paired
            if !paired { forget(&state) }
        case .deviceStatus(let status):
            let reconnected = status == .connected && state.device != .connected
            if status != .connected, state.device == .connected, let f = state.inFlight {
                state.telemetry.dropsDuringSend += 1
                state.telemetry.lastDropDuringSend = "\(f.item.kind), \(Int(now - f.startedAt)) s in"
            }
            state.device = status
            if status != .connected {
                state.shownReady = false
                state.probeOutstanding = false
            }
            if reconnected { probeSoon(&state) }
        case .characteristicsDiscovered:
            state.device = .connected
            markShownReady(&state)
        case .appStatus(let installed, let probe):
            guard probe == state.probe, state.probeOutstanding else { return }
            state.probeOutstanding = false
            // An answer for a watch that has since disconnected says nothing about the next connection.
            guard state.device == .connected else { return }
            switch installed {
            case true?:
                state.appInstalled = true
                markShownReady(&state)
            case false?:
                state.appInstalled = false
                reason = "app not installed"
            case nil:
                state.probesWithoutAnswer += 1
            }
        case .sendProgress(let send):
            if send == state.inFlight?.send { state.inFlight?.lastProgressAt = now }
        case .sendCompleted(let send, let result):
            completed(send: send, result, &state)
        case .received(let wire):
            received(wire, &state)
        case .receivedUnreadable:
            state.telemetry.received += 1
            state.telemetry.receivedMalformed += 1
            state.telemetry.lastReceivedAt = now
        case .appActive(let active):
            // Coming back to the foreground is when the user may have installed the app or fixed the watch.
            if active { probeSoon(&state) }
        case .setConfig(let config):
            guard config.revision != state.config?.revision else { return }
            state.config = config
            setDue(.config, &state)
        case .setStatus(let status):
            state.status = status
            // One already waiting for a better reason keeps it.
            let waiting = state.due[.status]
            let routine = waiting?.isRoutine ?? true && isRoutine(status, state)
            setDue(.status, &state)
            state.due[.status]?.isRoutine = routine
            state.due[.status]?.isAnswer = waiting?.isAnswer ?? false
            followAlerts(&state)
        case .alertsRaised(let ages):
            // The first time told stands.
            state.alertsRaisedAt = ages.reduce(into: [:]) {
                $0[$1.key] = state.alertsRaisedAt[$1.key] ?? now - $1.value
            }
        case .setHistory(let history):
            state.history = history
            setDue(.history, &state)
        case .sendResult(let message):
            queueResult(message, &state)
        case .tick:
            break
        }
    }

    /// Nothing in it is news, and nobody on the watch is waiting for fresh values.
    private func isRoutine(_ status: StatusPayload, _ state: WatchLinkState) -> Bool {
        if let until = state.freshUntil, now < until { return false }
        return state.sentStatus.map { status.differsOnlyByReadings(from: $0) } ?? false
    }

    private mutating func completed(send: Int, _ result: WatchSendResult, _ state: inout WatchLinkState) {
        // Any completion shows the channel is alive, so a run of stalls is broken.
        state.stallStreak = 0
        endSilence(&state)
        guard let f = state.inFlight, f.send == send else {
            state.telemetry.lateCompletions += 1
            lateCompletion(send: send, result, &state)
            return
        }
        state.inFlight = nil
        switch result {
        case .delivered:
            state.telemetry.delivered += 1
            state.telemetry.lastDeliveredAt = now
            state.backoffLevel = 0
            // Handed over after any stalled one and answered: the transport is past those, so nothing waits on.
            endWaits(&state)
            if state.due[f.item]?.version == f.version { remove(f.item, &state) }
            if f.item == .status, let status = state.status, state.due[.status]?.isAnswer == false {
                // What came in while this one went is judged against what the watch now has.
                let routine = isRoutine(status, state)
                state.due[.status]?.isRoutine = routine
            }
            if f.item == .status { statusDelivered(f.alerts, send: send, &state) }
            if f.item == .config { state.heldConfigRevision = f.configRevision }
        case .transientFailure(let why):
            state.telemetry.transientFailures += 1
            state.telemetry.lastFailure = why
            countAttempt(f, &state)
            let waited = state.backoffUntil
            backOff(&state)
            if f.pastWait, let next = state.backoffUntil {
                // What an alert went past still ends when it would have, so a result waits no longer for it: only
                // the alert's own next try is spaced.
                if let waited, waited > now {
                    state.backoffUntil = min(waited, next)
                } else {
                    state.backoffUntil = nil
                    state.alertHoldUntil = next
                }
            }
        case .appNotFound:
            state.telemetry.appNotFound += 1
            state.telemetry.lastFailure = "app not found"
            state.appInstalled = false
            reason = "app not found"
        case .undeliverable(let why):
            state.telemetry.undeliverable += 1
            state.telemetry.lastFailure = why
            // It can never go, so it's dropped at once rather than retried.
            if state.due[f.item]?.version == f.version {
                remove(f.item, &state)
                state.telemetry.dropped += 1
            }
        }
    }

    private mutating func received(_ wire: WireValue, _ state: inout WatchLinkState) {
        state.telemetry.received += 1
        state.telemetry.lastReceivedAt = now
        switch RemoteMessage.receive(wire) {
        case .message(let message):
            guard !message.kind.fromPhone else {
                state.telemetry.receivedUnexpected += 1
                return
            }
            shownReachable(&state)
            state.peerIsLegacy = false
            switch message {
            case .poll(let poll):
                state.heldConfigRevision = poll.configRevision
                if let config = state.config, poll.configRevision != config.revision { setDue(.config, &state) }
                if state.status != nil {
                    setDue(.status, &state)
                    state.due[.status]?.isAnswer = true
                }
                if poll.freshGlucose { state.freshUntil = now + configuration.freshLasts }
                if poll.wantsHistory { effects.append(.host(.history(after: poll.historyAfter))) }
                if poll.freshGlucose { effects.append(.host(.refreshGlucose)) }
                if poll.userActed { effects.append(.host(.userInteraction)) }
                if poll.noScreenPump != state.peerHandlesNoScreenPump {
                    state.peerHandlesNoScreenPump = poll.noScreenPump
                    effects.append(.host(.watchHandlesNoScreenPump(poll.noScreenPump)))
                }
                if let id = poll.awaitingRequestId { effects.append(.host(.outcome(requestId: id))) }
            case .bolus(let p): effects.append(.host(.bolus(p)))
            case .cancel(let p): effects.append(.host(.cancel(p)))
            case .dismiss(let p): effects.append(.host(.dismiss(p)))
            case .alertAction(let p): effects.append(.host(.alertAction(p)))
            case .reviewUnknown(let p): effects.append(.host(.reviewUnknown(p)))
            case .clearUnknown(let p): effects.append(.host(.clearUnknown(p)))
            case .status, .config, .history, .bolusOutcome, .dismissResult, .incompatible, .unknownReview,
                .clearUnknownResult:
                break
            }
        case .legacy(let message):
            state.telemetry.receivedLegacy += 1
            shownReachable(&state)
            state.peerIsLegacy = true
            // A cancel is never gated, so the old app's is acted on too; nothing else of version 1 is.
            if message.kind == LegacyV1.cancelKind {
                effects.append(
                    .host(
                        .cancel(
                            CancelPayload(
                                requestId: LegacyV1.cancelRequestId, bolusRequestId: nil))))
            }
            guard let reply = LegacyV1.reply(to: message) else { return }
            let n = state.nextLegacy
            state.nextLegacy += 1
            state.legacyOrder.append(n)
            setDue(.legacyReply(n), &state, legacy: reply)
            while state.legacyOrder.count > configuration.maxQueuedLegacyReplies,
                let oldest = state.legacyOrder.first(where: { state.inFlight?.item != .legacyReply($0) })
            {
                remove(.legacyReply(oldest), &state)
                state.telemetry.dropped += 1
            }
        case .otherVersion(let version):
            state.telemetry.receivedOtherVersion += 1
            shownReachable(&state)
            setDue(.incompatible, &state, message: .incompatible(IncompatiblePayload(peerVersion: version)))
        case .malformed(let error):
            state.telemetry.receivedMalformed += 1
            state.telemetry.lastFailure = "malformed: \(error)"
            shownReachable(&state)
            if let id = RemoteMessage.unreadableBolusRequestId(wire) {
                effects.append(.host(.unreadableBolus(requestId: id)))
            }
        case .unrecognized:
            state.telemetry.receivedUnexpected += 1
        }
    }

    /// A completion for a send the watchdog gave up on. It's no longer with the SDK, so the wait for it
    /// ends; if it got there and its content is still the newest, it isn't sent again. A failure was
    /// already counted when it stalled.
    private mutating func lateCompletion(send: Int, _ result: WatchSendResult, _ state: inout WatchLinkState) {
        guard let i = state.stalled.firstIndex(where: { $0.send == send }) else { return }
        let s = state.stalled.remove(at: i)
        // Only a hold still running moves to the newest stalled send left of its kind. One already ended, by a
        // new connection or by running out, stays ended: a send stalled on the last connection mustn't hold up
        // this one's.
        func left(pastWait: Bool) -> LinkSeconds? {
            state.stalled.last { $0.pastWait == pastWait }.map(\.holdUntil).flatMap { $0 > now ? $0 : nil }
        }
        if state.stalledHoldUntil != nil { state.stalledHoldUntil = left(pastWait: false) }
        if state.alertHoldUntil != nil { state.alertHoldUntil = left(pastWait: true) }
        guard result == .delivered else { return }
        state.telemetry.lateDeliveries += 1
        state.telemetry.lastDeliveredAt = now
        if state.due[s.item]?.version == s.version, state.inFlight?.item != s.item { remove(s.item, &state) }
        if s.item == .status { statusDelivered(s.alerts, send: send, &state) }
        if s.item == .config { state.heldConfigRevision = s.configRevision }
    }

    // MARK: Readiness

    /// A message from the watch shows it's connected and the app is on it.
    private mutating func shownReachable(_ state: inout WatchLinkState) {
        guard state.paired else { return }
        state.device = .connected
        state.appInstalled = true
        markShownReady(&state)
    }

    /// The watch just became able to take messages: it gets a status, and the config in full unless it is known to
    /// hold it already (`keepsConfigAcrossConnections`).
    mutating func becameReady(_ state: inout WatchLinkState) {
        reason = "ready"
        state.backoffLevel = 0
        // A new connection or registration: a send stalled on the last one doesn't hold this one up, now or
        // when a later send's late answer moves the hold to the newest stalled one. It's still kept, so a late
        // answer that it got there settles it.
        endWaits(&state)
        state.readySince = now
        if let config = state.config,
            !configuration.keepsConfigAcrossConnections || state.heldConfigRevision != config.revision
        {
            setDue(.config, &state)
        }
        if state.status != nil { setDue(.status, &state) }
    }

    /// Nothing waits for a backoff or a stalled send any more. The stalled ones are kept for a late answer.
    private mutating func endWaits(_ state: inout WatchLinkState) {
        state.backoffUntil = nil
        state.stalledHoldUntil = nil
        state.alertHoldUntil = nil
        for i in state.stalled.indices { state.stalled[i].holdUntil = min(state.stalled[i].holdUntil, now) }
    }

    private mutating func probeSoon(_ state: inout WatchLinkState) {
        state.nextProbeAt = nil
        state.probeRequested = true
        state.probesWithoutAnswer = 0
        state.probeOutstanding = false
    }

    /// The watch has been shown ready; an outstanding probe no longer matters.
    private mutating func markShownReady(_ state: inout WatchLinkState) {
        state.shownReady = true
        state.probeOutstanding = false
        state.probesWithoutAnswer = 0
    }

    mutating func probeIfDue(_ state: inout WatchLinkState) {
        guard !state.probeOutstanding, let at = WatchLinkReducer.probeTime(state, configuration: configuration),
            now >= at
        else { return }
        let intervals = configuration.probeIntervals
        state.probe += 1
        state.probeOutstanding = true
        state.probeRequested = false
        state.nextProbeAt = now + intervals[min(state.probesWithoutAnswer, intervals.count - 1)]
        state.telemetry.probes += 1
        effects.append(.probeAppStatus(probe: state.probe))
    }

    // MARK: Sending

    mutating func pump(_ state: inout WatchLinkState) {
        guard state.isReady, state.inFlight == nil else { return }
        let waiting = state.backoffUntil != nil || state.stalledHoldUntil != nil
        let held = state.stalledHoldUntil != nil || state.alertHoldUntil != nil
        let alertGoes = (waiting || held) && newAlertMayGo(state, held: held)
        for item in WatchLinkReducer.order(state, configuration: configuration) {
            guard var pending = state.due[item] else { continue }
            if item.isResult {
                // One waiting goes ahead of the alert that ends the wait, once, so it's never behind it.
                guard !waiting || (alertGoes && !pending.wentPastWait) else { continue }
                if waiting {
                    pending.wentPastWait = true
                    state.due[item] = pending
                }
            } else {
                guard !(waiting || held) || (alertGoes && item == .status) else { continue }
                if let until = WatchLinkReducer.heldUntil(item, state, configuration: configuration), now < until {
                    continue
                }
            }
            guard let wire = wire(for: item, pending, state) else {
                remove(item, &state)
                continue
            }
            state.inFlight = .init(
                send: state.nextSend, item: item, version: pending.version, startedAt: now, lastProgressAt: now)
            if item == .config { state.inFlight?.configRevision = state.config?.revision }
            if item == .status {
                state.sentStatus = state.status
                state.statusSentAt = now
                alertsSent(pastWait: waiting || held, &state)
            }
            state.nextSend += 1
            state.telemetry.transmits += 1
            effects.append(.transmit(send: state.nextSend - 1, wire))
            return
        }
    }

    /// Whether a status with a new alert may go although the link is waiting. Past a backoff or an alert's hold only
    /// while the alert hasn't been handed over yet (after that its own failures space its tries), and past a hold
    /// only while no send with it, and few sends at all, may still be with the transport: one that's there needs no
    /// second.
    private func newAlertMayGo(_ state: WatchLinkState, held: Bool) -> Bool {
        var alerts = state.alertsOnTheirWay(configuration)
        if state.backoffUntil != nil || state.alertHoldUntil != nil {
            alerts = alerts.filter { state.alertTries[$0, default: 0] == 0 }
        }
        if held {
            let withTransport = state.stalled.filter { $0.holdUntil > now }
            guard withTransport.count < configuration.maxSendsWithTransport else { return false }
            for send in withTransport { alerts.subtract(send.alerts.all) }
        }
        return !alerts.isEmpty
    }

    // MARK: Alerts on their way

    /// A new status: alerts it no longer lists are forgotten, so one that comes back is new again.
    private mutating func followAlerts(_ state: inout WatchLinkState) {
        guard let status = state.status else { return }
        let listed = WatchLinkState.toAnnounce(status)
        // Handed over is enough: the watch may have it though no completion said so.
        let mayHold = state.deliveredAlerts.union(state.alertTries.keys)
        for id in mayHold.subtracting(status.alerts.map(\.id)) { state.leftAtSend[id] = state.nextSend }
        state.inFlight?.alerts.keep(listed)
        for i in state.stalled.indices { state.stalled[i].alerts.keep(listed) }
        state.deliveredAlerts.formIntersection(listed)
        state.alertTries = state.alertTries.filter { listed.contains($0.key) }
        for i in state.telemetry.alertTimings.indices
        where state.telemetry.alertTimings[i].isOpen && !listed.contains(state.telemetry.alertTimings[i].id) {
            state.telemetry.alertTimings[i].clearedAt = now
        }
        let followed = Set(state.telemetry.alertTimings.filter(\.isOpen).map(\.id))
        let new = listed.subtracting(state.deliveredAlerts).subtracting(followed)
        for alert in status.alerts where new.contains(alert.id) && alert.intent == .alert {
            state.telemetry.alertTimings.append(
                AlertTiming(
                    severity: alert.severity, raisedAt: state.alertsRaisedAt[alert.id], handedAt: now,
                    waitedOn: waitingOn(state), id: alert.id))
        }
        let over = state.telemetry.alertTimings.count - configuration.alertTimingLimit
        if over > 0 { state.telemetry.alertTimings.removeFirst(over) }
    }

    private func waitingOn(_ state: WatchLinkState) -> String? {
        if !state.isReady { return "the watch (\(state.paired ? state.device.rawValue : "not paired"))" }
        if let f = state.inFlight { return "a send in flight for \(Int(now - f.startedAt)) s" }
        if state.stalledHoldUntil != nil || state.alertHoldUntil != nil { return "a stalled send" }
        if state.backoffUntil != nil { return "a backoff" }
        return nil
    }

    /// The status just put in flight carries these alerts.
    private mutating func alertsSent(pastWait: Bool, _ state: inout WatchLinkState) {
        let new = state.newAlerts
        let omits = new.filter { state.leftAtSend[$0] != nil }
        state.inFlight?.alerts = .init(brings: new.subtracting(omits), omits: omits)
        state.inFlight?.pastWait = pastWait
        // The first try starts its own run of backoffs: the failures before it weren't its.
        if new.contains(where: { state.alertTries[$0, default: 0] == 0 }) { state.backoffLevel = 0 }
        for id in new { state.alertTries[id, default: 0] += 1 }
        for i in state.telemetry.alertTimings.indices
        where state.telemetry.alertTimings[i].isOpen && new.contains(state.telemetry.alertTimings[i].id) {
            state.telemetry.alertTimings[i].tries += 1
            guard !omits.contains(state.telemetry.alertTimings[i].id) else { continue }
            state.telemetry.alertTimings[i].sentAt = state.telemetry.alertTimings[i].sentAt ?? now
        }
    }

    /// A status that went for these alerts got to the watch.
    private mutating func statusDelivered(
        _ alerts: WatchLinkState.NewAlerts, send: Int, _ state: inout WatchLinkState
    ) {
        let delivered = alerts.brings
        state.deliveredAlerts.formUnion(delivered)
        // It showed every alert that left before it went as gone; those that came back go now.
        state.leftAtSend = state.leftAtSend.filter { send < $0.value }
        if !alerts.omits.isEmpty { setDue(.status, &state) }
        for id in delivered { state.alertTries[id] = nil }
        for i in state.telemetry.alertTimings.indices
        where state.telemetry.alertTimings[i].isOpen && delivered.contains(state.telemetry.alertTimings[i].id) {
            state.telemetry.alertTimings[i].deliveredAt = now
        }
    }

    private func wire(for item: OutboxItem, _ pending: WatchLinkState.Pending, _ state: WatchLinkState) -> WireValue? {
        switch item {
        case .outcome, .dismissResult, .unknownOutcomeAnswer, .incompatible: return pending.message?.wire
        case .legacyReply: return pending.legacy
        case .config: return state.config.map { RemoteMessage.config($0).wire }
        // Stamped as it goes, not as it was built: the watch ages each value from the status's sentAt plus the
        // time since it arrived, so a status built an hour ago and resent now unstamped would make every value
        // in it look an hour younger than it is.
        case .status:
            return state.status.map {
                var status = $0
                // Left out once, for the watch to see them gone (`leftAtSend`).
                status.alerts.removeAll { $0.intent == .alert && state.leftAtSend[$0.id] != nil }
                if let epoch { status.sentAt = max(status.sentAt, epoch) }
                return RemoteMessage.status(status).wire
            }
        case .history:
            return state.history.map {
                var history = $0
                if let epoch { history.sentAt = max(history.sentAt, epoch) }
                return RemoteMessage.history(history).wire
            }
        }
    }

    private mutating func stall(_ state: inout WatchLinkState) {
        guard let f = state.inFlight else { return }
        state.inFlight = nil
        state.telemetry.stalls += 1
        state.telemetry.lastFailure = "no completion"
        let holdUntil = f.lastProgressAt + configuration.stalledSendHold
        state.stalled.append(
            .init(
                send: f.send, item: f.item, version: f.version, holdUntil: holdUntil, alerts: f.alerts,
                pastWait: f.pastWait, configRevision: f.configRevision))
        if state.stalled.count > configuration.maxStalledKept {
            state.stalled.removeFirst(state.stalled.count - configuration.maxStalledKept)
        }
        if f.pastWait {
            state.alertHoldUntil = holdUntil > now ? holdUntil : nil
        } else {
            state.stalledHoldUntil = holdUntil > now ? holdUntil : nil
        }
        countAttempt(f, &state)
        noteSilence(f, &state)
        state.stallStreak += 1
        reason = "send stalled"
        if state.stallStreak >= configuration.stallsBeforeReregister,
            state.lastReregisterAt.map({ now - $0 >= configuration.minReregisterInterval }) ?? true
        {
            state.stallStreak = 0
            state.lastReregisterAt = now
            state.telemetry.reregistrations += 1
            effects.append(.reregister)
            reason = "re-registered after stalls"
            // The rebuilt registration has to show it's ready again before anything more goes.
            state.shownReady = false
            probeSoon(&state)
        }
        // One that went past a wait is spaced by its own hold: a backoff would hold results up too.
        if !f.pastWait { backOff(&state) }
    }

    /// A send got no completion. It counts towards `sendsStuck` only when the watch was heard from since the run
    /// began and around the time the send went, so it was there to take it. One message counts one send: a watch
    /// that goes out of reach right after its last one isn't there for the next.
    private func noteSilence(_ f: WatchLinkState.InFlight, _ state: inout WatchLinkState) {
        let since = state.silentSince ?? f.startedAt
        state.silentSince = since
        guard let heard = state.telemetry.lastReceivedAt, heard >= since, heard != state.silentHeardAt,
            abs(f.startedAt - heard) <= configuration.heardNearSend
        else { return }
        state.silentHeardAt = heard
        state.silentWhileHeard += 1
    }

    private func endSilence(_ state: inout WatchLinkState) {
        state.silentSince = nil
        state.silentWhileHeard = 0
        state.silentHeardAt = nil
    }

    private mutating func backOff(_ state: inout WatchLinkState) {
        let steps = configuration.backoff
        state.backoffLevel = min(state.backoffLevel + 1, steps.count)
        let base = steps[state.backoffLevel - 1]
        state.backoffUntil = now + base * (1 + max(0, min(1, jitter)) * configuration.backoffJitter)
    }

    private mutating func countAttempt(_ f: WatchLinkState.InFlight, _ state: inout WatchLinkState) {
        guard var pending = state.due[f.item], pending.version == f.version else { return }
        pending.attempts += 1
        let bringsAlert = f.item == .status && !state.alertsOnTheirWay(configuration).isEmpty
        if pending.attempts >= (bringsAlert ? configuration.maxAlertAttempts : configuration.maxAttempts) {
            remove(f.item, &state)
            state.telemetry.dropped += 1
        } else {
            state.due[f.item] = pending
        }
    }

    // MARK: The outbox

    private mutating func setDue(
        _ item: OutboxItem, _ state: inout WatchLinkState, message: RemoteMessage? = nil, legacy: WireValue? = nil
    ) {
        state.contentVersion += 1
        if item == .history, state.due[.history] == nil { state.historyWantedAt = now }
        state.due[item] = .init(message: message, legacy: legacy, version: state.contentVersion)
    }

    private mutating func queueResult(_ message: RemoteMessage, _ state: inout WatchLinkState) {
        let item: OutboxItem
        switch message {
        case .bolusOutcome(let p):
            item = .outcome(requestId: p.requestId)
            // Outcomes reach the link from more than one task, so a newer one can be queued before an
            // older one. The older one never replaces it: a queued outcome only moves forward.
            if case .bolusOutcome(let queued)? = state.due[item]?.message, !queued.outcome.canMove(to: p.outcome) {
                return
            }
        case .dismissResult(let p):
            item = .dismissResult(requestId: p.requestId)
        case .unknownReview(let p):
            item = .unknownOutcomeAnswer(requestId: p.requestId)
        case .clearUnknownResult(let p):
            item = .unknownOutcomeAnswer(requestId: p.requestId)
        default:
            return
        }
        if !state.resultOrder.contains(item) { state.resultOrder.append(item) }
        setDue(item, &state, message: message)
        // Over the cap, the other answers go before bolus outcomes, oldest first, never the one in flight.
        while state.resultOrder.count > configuration.maxQueuedResults {
            let candidates = state.resultOrder.filter { state.inFlight?.item != $0 }
            guard
                let oldest = candidates.first(where: {
                    if case .outcome = $0 { false } else { true }
                }) ?? candidates.first
            else { break }
            remove(oldest, &state)
            state.telemetry.dropped += 1
        }
    }

    private mutating func remove(_ item: OutboxItem, _ state: inout WatchLinkState) {
        state.due[item] = nil
        switch item {
        case .outcome, .dismissResult, .unknownOutcomeAnswer: state.resultOrder.removeAll { $0 == item }
        case .legacyReply(let n): state.legacyOrder.removeAll { $0 == n }
        case .history: state.historyWantedAt = nil
        case .incompatible, .config, .status: break
        }
    }

    /// The watch was deselected: nothing queued for it is wanted any more.
    private mutating func forget(_ state: inout WatchLinkState) {
        state.device = .unknown
        state.shownReady = false
        state.appInstalled = nil
        state.due = [:]
        state.resultOrder = []
        state.legacyOrder = []
        state.peerIsLegacy = false
        // Another watch may be chosen, perhaps running an older app: it's shown a pump with no screen as bolused
        // from the phone only until its own poll says otherwise.
        if state.peerHandlesNoScreenPump {
            state.peerHandlesNoScreenPump = false
            effects.append(.host(.watchHandlesNoScreenPump(false)))
        }
        state.inFlight = nil
        state.backoffUntil = nil
        state.backoffLevel = 0
        state.stallStreak = 0
        endSilence(&state)
        state.stalled = []
        state.stalledHoldUntil = nil
        state.alertHoldUntil = nil
        state.deliveredAlerts = []
        state.alertTries = [:]
        state.leftAtSend = [:]
        state.historyWantedAt = nil
        state.sentStatus = nil
        state.statusSentAt = nil
        state.freshUntil = nil
        state.heldConfigRevision = nil
        state.probeOutstanding = false
        state.nextProbeAt = nil
        state.probeRequested = false
        state.probesWithoutAnswer = 0
    }
}
