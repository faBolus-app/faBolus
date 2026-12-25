import Alerts
import Foundation
import PumpSession
import RemoteProtocol
import WatchLink
import faBolusCore
import os

let hostLog = Logger(subsystem: "com.fabolus.app", category: "remote")

/// What the host reads and does. `SessionRemoteServices` is the app's; tests use a fake.
public protocol RemoteHostServices: Sendable {
    /// The pump's state with glucose merged from any backup source, and where the glucose came from.
    func pump() async -> (PumpState, GlucoseProvenance)
    func bolusBlock() async -> BolusBlock?
    func ledgerEntry(_ key: RemoteBolusLedger.Key) async -> RemoteBolusLedger.Entry?
    /// Refresh the dose inputs and compose the request (`PumpSession.prepareDose`, `DoseComposer.composeRemote`).
    func compose(
        _ request: RemoteDoseRequest, access: AccessPolicy.AccessContext, remoteSizeLimitUnits: Double?,
        oddCarbs: OddCarbs?
    ) async -> RemoteDoseDecision
    func deliver(_ dose: ComposedDose) async -> DeliveryResult
    /// Cancels the bolus in progress, or with `expected` only that bolus, and names the bolus it cancelled by
    /// (`PumpSession.cancelBolus(onlyIf:)`).
    func cancelBolus(onlyIf expected: Int?) async -> (result: CancelResult, bolusId: Int?)
    /// Cancels one request's bolus, at whatever stage it is, and nothing else (`PumpSession.cancelBolus(for:)`).
    func cancelBolus(for key: RemoteBolusLedger.Key) async -> (result: CancelResult, bolusId: Int?)
    func dismiss(_ alert: PumpAlert) async -> DismissOutcome
    /// The watch answered an action of one of the phone's own alerts (`ActiveAlert`): Bolus or Dismiss
    /// addresses it (withdrawn from the phone and every remote), Acknowledge stops its repeat and alarm.
    /// Nothing here doses.
    func alertActionTaken(_ alert: ActiveAlert, action: AlertActionToken) async
    /// The user acted on the watch on purpose: an interaction with a pump that tracks one.
    func userInteraction() async
    func refreshGlucose() async
    func glucoseHistory(since: Date) async -> [faBolusCore.GlucoseReading]
    /// When Control-IQ last auto-corrected: the newest such event in the session's logbook projection,
    /// `nil` when none is known.
    func lastAutoCorrection() async -> Date?
    /// The newest bolus of the pump's history the phone holds, for the Last bolus detail (`LastBolus`).
    func lastHistoryBolus() async -> RecordedBolus?
    /// A remote's request refused before the ledger: for the "Remote bolus refused" notification.
    func remoteBolusRefused(requestId: String, reason: String) async
    /// A refusal the ledger holds for a request that never became an entry.
    func ledgerRefusal(_ key: RemoteBolusLedger.Key) async -> RemoteBolusLedger.RemoteRefusal?
    /// Record a refusal in the ledger, so the request's resend gets it after a restart too.
    func recordRefusal(_ key: RemoteBolusLedger.Key, reason: String, confirmations: [DoseConfirmation.Kind]) async
    /// The extended bolus in flight, from the ledger, so the status shows its later part.
    func extendedInFlight() async -> RemoteBolusLedger.Entry?
    /// Two boluses may be going: an extended bolus may still be running (`PumpSession.extendedBolusMayBeRunning`).
    /// Only then is a cancel aimed at the bolus it names.
    func extendedBolusMayBeRunning() async -> Bool
    /// On a pump with no screen, the unknown outcomes still blocking beside the pump's last bolus and IOB read
    /// just now (`AppModel.reviewUnknownOutcomes`); `nil` when there are none or the pump couldn't be read.
    func reviewUnknownOutcomes() async -> UnknownOutcomeReview?
    /// Clear the outcomes `review` showed (`AppModel.clearUnknownOutcomesInApp`): false, and nothing cleared,
    /// once its read is over two minutes old or on a pump with its own screen.
    func clearUnknownOutcomes(_ review: UnknownOutcomeReview) async -> Bool
}

/// The phone's settings the remote depends on.
public struct RemoteSettings: Sendable {
    public var access: AccessPolicy.AccessContext
    public var remoteSizeLimitUnits: Double?
    public var preferences: WatchPreferences
    /// The freshness windows the phone uses (`PumpSession.freshness`); the watch's staleness follows them.
    public var freshness: FreshnessThresholds

    public init(
        access: AccessPolicy.AccessContext, remoteSizeLimitUnits: Double?, preferences: WatchPreferences,
        freshness: FreshnessThresholds = .standard
    ) {
        self.access = access
        self.remoteSizeLimitUnits = remoteSizeLimitUnits
        self.preferences = preferences
        self.freshness = freshness
    }
}

/// Answers one remote from the pump session, the ledger and the alerts, through its link.
///
/// What it holds in memory only makes a repeated message harmless while this process runs: the requests
/// being worked on now. Everything a relaunched phone needs to answer a watch that was waiting is durable
/// elsewhere, written before the watch is told:
/// - A bolus's every move is in the ledger before it is sent, and an outcome the watch asks for again, by a
///   poll or a resent request, comes from there. A request the ledger has is never delivered again, and
///   one left in flight by a dead process reads back as unknown, which blocks until history settles it.
/// - A request refused before it became an entry, or cancelled before it reached the session, is recorded
///   in the ledger as refused, so a copy that arrives later gets the same answer.
/// - A request the phone said it had but hadn't recorded when it died was never sent to the pump; the
///   watch's poll gets no answer, and a copy that comes later is a new attempt, delivered at most once.
/// - The last few dismiss results are saved (`DismissResultPersisting`), because a dismiss judged again
///   could clear the same alert raised again since; and the last few cancels' request IDs
///   (`HandledCancelPersisting`), because a copy acted on again could stop another bolus.
/// A status is built from the session's state each time.
public actor RemoteHost {
    public let peer: RemotePeer
    private var peerId: String { peer.id }
    private let link: WatchLink
    private let services: any RemoteHostServices
    private let dismissStore: (any DismissResultPersisting)?
    private let cancelStore: (any HandledCancelPersisting)?
    private let clock: @Sendable () -> Date

    private var settings: RemoteSettings
    private var config: WatchConfig
    private var alerts: [ActiveAlert] = []
    private var missedMealPrefill: BolusPrefill?
    /// Bolus requests being composed or delivered, and the furthest outcome sent for each.
    private var boluses: [String: OutcomeToken] = [:]
    /// Requests still being composed, not yet handed to the session. A cancel can't reach the session for
    /// these (it has no bolus yet), so it stops them here.
    private var composing: Set<String> = []
    private var cancelledBeforeStart: Set<String> = []
    /// Damaged copies whose answer is still being looked up, each with its own claim number. A readable
    /// copy that arrives meanwhile takes the request over (`accept`) by removing the claim; the damaged
    /// copy's handler then answers nothing. Once that handler commits to an answer it removes the claim
    /// itself, and a readable copy after that is a duplicate.
    private var unreadableClaims: [String: Int] = [:]
    private var nextUnreadableClaim = 0
    /// Orders status refreshes: one that started earlier and finished later is dropped.
    private var statusTicket = 0
    private var lastStatus: StatusPayload?
    private var dismissing: Set<String> = []
    private var dismissResults: [(requestId: String, payload: DismissResultPayload)] = []
    /// Reviews of the unknown outcomes sent to the watch, by request, each with what it showed: a clear lifts
    /// only those, and only while that read is fresh. In memory only: after a relaunch a clear is answered
    /// stale and the watch asks for a new review, read again.
    private var reviews: [(requestId: String, payload: UnknownReviewPayload, review: UnknownOutcomeReview?)] = []
    private var reviewing: Set<String> = []
    /// Clears answered, so a repeat gets the same answer.
    private var clears: [(requestId: String, payload: ClearUnknownResultPayload)] = []
    private var clearing: Set<String> = []
    private var cancelling = false
    /// The watch app said in its last poll that it handles a pump with no screen of its own: until it does, such
    /// a pump shows as bolused from the phone only. Its requests carry it too, which the composer checks.
    private var watchHandlesNoScreenPump = false
    /// Cancels already acted on, by request ID, saved across launches. A second copy of one (the link delivered
    /// it twice) is dropped: with two boluses running it would otherwise stop the one the first copy left
    /// running, unasked. A second press is a new request ID and goes through. The old app's cancels all carry one
    /// ID (`LegacyV1.cancelRequestId`) and are never dropped: it sent the same ID on every press.
    private var handledCancels: [String] = []
    /// Cancels taken but not yet acted on, each with how many of its acts are still to come (its own, and the
    /// follow-up for a request it stopped while composing): left out of the saved list until all have.
    private var unactedCancels: [String: Int] = [:]
    /// The cancels the pass with the session acts for, once per act, saved as acted when it ends.
    private var passCancels: [String] = []
    /// Requests being composed when a cancel named them, with each such cancel: `bolus` acts for them once the
    /// compose says whether the pump has anything of the request to stop.
    private var composeCancels: [String: [String]] = [:]
    /// Asks made while a pass was with the session, in order: it runs each once it returns (a press for whatever
    /// runs again, because the first may have found nothing to stop before a delivery started).
    private var cancelAsks: [CancelAsk] = []
    /// Bolus requests a cancel named before they reached the phone, as when the watch's first send was lost
    /// and the user cancelled while it was still resending: a copy that arrives later is refused, not
    /// delivered. The ledger records each as a refusal; this is its synchronous copy, for a copy that
    /// arrives before that record is written.
    private var cancelledRequests: [String] = []
    /// A cancel the session couldn't confirm is tried again this many more times, this far apart, while the
    /// pump may still be delivering.
    var cancelRetries = 3
    var cancelRetryDelay: Duration = .seconds(2)
    private var started = false

    static let maxDismissResults = 16
    static let maxReviews = 4
    static let maxCancelledRequests = 16
    static let historySpan: TimeInterval = 24 * 3600

    /// - Parameters:
    ///   - dismissResults: where the last dismiss results are kept across launches; `nil` keeps them in memory
    ///     only.
    ///   - handledCancels: where the last cancels' request IDs are kept across launches; `nil` keeps them in
    ///     memory only.
    public init(
        link: WatchLink, services: any RemoteHostServices, settings: RemoteSettings, peer: RemotePeer = .watch,
        dismissResults: (any DismissResultPersisting)? = nil, handledCancels: (any HandledCancelPersisting)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.link = link
        self.services = services
        self.settings = settings
        self.peer = peer
        self.clock = clock
        dismissStore = dismissResults
        cancelStore = handledCancels
        self.handledCancels = Array((handledCancels?.load() ?? []).suffix(Self.maxCancelledRequests))
        self.dismissResults = (dismissResults?.load() ?? []).suffix(Self.maxDismissResults).map {
            (requestId: $0.requestId, payload: $0)
        }
        config = Self.config(settings, for: peer)
    }

    private static func config(_ settings: RemoteSettings, for peer: RemotePeer) -> WatchConfig {
        ConfigComposer.compose(
            settings.preferences, access: settings.access, freshness: settings.freshness, surface: peer.surface)
    }

    /// Start answering the watch. Call once, after the link is started.
    public func start() async {
        guard !started else { return }
        started = true
        let config = config
        await submit(.setConfig(config))
        await refreshStatus()
        let requests = await MainActor.run { link.hostRequests }
        Task { [weak self] in
            for await request in requests {
                guard let self else { return }
                await self.accept(request)
            }
        }
    }

    // MARK: From the app

    public func settingsChanged(_ settings: RemoteSettings) async {
        self.settings = settings
        let next = Self.config(settings, for: peer)
        if next != config {
            config = next
            await submit(.setConfig(next))
        }
        await refreshStatus()
    }

    /// The pump was forgotten: the dismiss results named its alerts.
    public func forgetDismissResults() {
        dismissResults = []
        saveDismissResults()
    }

    /// A backup glucose source has a new reading. The pump's own changes come as pump events; this one
    /// doesn't, so the app calls it.
    public func glucoseChanged() async { await refreshStatus() }

    /// `AlertSnapshot.active`, on every snapshot.
    /// - Parameter raisedAt: `AlertSnapshot.raisedAt`, for the alert times in the diagnostics export.
    public func alertsChanged(
        _ active: [ActiveAlert], missedMealPrefill: BolusPrefill? = nil, raisedAt: [String: Date] = [:]
    ) async {
        guard active != alerts || missedMealPrefill != self.missedMealPrefill else { return }
        alerts = active
        self.missedMealPrefill = missedMealPrefill
        let now = now
        let ages = active.compactMap { alert in
            raisedAt[alert.identifier].map {
                (StatusComposer.wireId(alert.identifier), max(0, now.timeIntervalSince($0)))
            }
        }
        await submit(.alertsRaised(Dictionary(ages) { first, _ in first }))
        await refreshStatus()
    }

    /// Every pump session event. Any of them can change the status; a bolus outcome for this remote is
    /// also sent as the bolus's own message.
    public func pumpEvent(_ event: PumpEvent) async {
        switch event {
        // A finished sync may have found a newer auto-correction; the sync's other steps change nothing
        // the status shows.
        case .historySync(.idle): break
        case .historySync, .pumpFound: return
        default: break
        }
        if case .bolusOutcome(let key, let outcome) = event, key.peerId == peerId {
            let entry = await services.ledgerEntry(key)
            await sendOutcome(
                BolusOutcomePayload(
                    requestId: key.requestId, outcome: outcome, requestedUnits: entry?.request.totalUnits,
                    sentAt: now, wording: await wording()))
        }
        await refreshStatus()
    }

    // MARK: From the watch

    /// Takes one request in the order the watch sent it. The bookkeeping that makes a duplicate harmless
    /// happens here, before any wait, so a resend that arrives while the first is being worked on is
    /// recognized; the slow part then runs on its own.
    func accept(_ request: HostRequest) {
        switch request {
        case .bolus(let p):
            // A damaged copy that hasn't answered yet gives way: this readable copy is the request, worked on
            // once, here. The damaged copy's handler finds its claim gone and says nothing.
            if unreadableClaims.removeValue(forKey: p.requestId) != nil {
                boluses[p.requestId] = .received
                composing.insert(p.requestId)
                Task { await self.bolus(p) }
                return
            }
            if let current = boluses[p.requestId] {
                Task { await self.answerDuplicate(p.requestId, current) }
                return
            }
            boluses[p.requestId] = .received
            composing.insert(p.requestId)
            Task { await self.bolus(p) }
        case .cancel(let p):
            // Never gated. A copy of a cancel already taken is dropped (`handledCancels`).
            if p.requestId != LegacyV1.cancelRequestId {
                if handledCancels.contains(p.requestId) { return }
                handledCancels.append(p.requestId)
                if handledCancels.count > Self.maxCancelledRequests { handledCancels.removeFirst() }
                let named = p.bolusRequestId
                let wasComposing = named.map(composing.contains) ?? false
                unactedCancels[p.requestId] = wasComposing ? 2 : 1
                if let id = named, wasComposing { composeCancels[id, default: []].append(p.requestId) }
            }
            // Every request still being composed, or answered without reaching the session, is stopped here
            // (`bolus`), and one named that hasn't arrived (or only a damaged copy, which a readable one may still
            // take over) is refused when it does: no dose a cancel came for goes after it.
            var refused = composing
            cancelledBeforeStart.formUnion(composing)
            let named = p.bolusRequestId
            if let id = named, boluses[id] == nil || unreadableClaims[id] != nil { refused.insert(id) }
            // One named that has been handed to the session, perhaps before its ledger entry: the session stops it
            // (`routeCancel`).
            let handedOff = named.map { boluses[$0] != nil && !composing.contains($0) } ?? false
            let wasComposing = named.map(composing.contains) ?? false
            let fresh = refused.filter { !cancelledRequests.contains($0) }.sorted()
            for id in fresh {
                cancelledRequests.append(id)
                if cancelledRequests.count > Self.maxCancelledRequests { cancelledRequests.removeFirst() }
            }
            Task {
                await self.routeCancel(
                    p, refusing: fresh, wasComposing: wasComposing, handedOff: handedOff)
            }
        case .dismiss(let p):
            if let done = dismissResults.first(where: { $0.requestId == p.requestId }) {
                Task { await self.submit(.sendResult(.dismissResult(done.payload))) }
                return
            }
            guard dismissing.insert(p.requestId).inserted else { return }
            Task { await self.dismiss(p) }
        case .alertAction(let p):
            // Only an action the alert offers, on an alert still showing; a repeat finds it gone.
            guard let alert = alerts.first(where: { StatusComposer.wireId($0.identifier) == p.alertId }),
                StatusComposer.actions(for: alert).contains(p.action)
            else { return }
            Task { await self.services.alertActionTaken(alert, action: p.action) }
        case .reviewUnknown(let p):
            // A repeat gets the review already sent, never a new read under the ID the watch will clear by.
            if let done = reviews.first(where: { $0.requestId == p.requestId }) {
                Task { await self.submit(.sendResult(.unknownReview(done.payload))) }
                return
            }
            guard reviewing.insert(p.requestId).inserted else { return }
            Task { await self.review(p) }
        case .clearUnknown(let p):
            if let done = clears.first(where: { $0.requestId == p.requestId }) {
                Task { await self.submit(.sendResult(.clearUnknownResult(done.payload))) }
                return
            }
            guard clearing.insert(p.requestId).inserted else { return }
            Task { await self.clear(p) }
        case .userInteraction:
            Task { await self.services.userInteraction() }
        case .watchHandlesNoScreenPump(let handles):
            watchHandlesNoScreenPump = handles
            Task { await self.refreshStatus() }
        case .outcome(let id):
            Task { await self.resendOutcome(id) }
        case .history(let after):
            Task { await self.sendHistory(after: after) }
        case .refreshGlucose:
            Task {
                await self.services.refreshGlucose()
                await self.refreshStatus()
            }
        case .unreadableBolus(let id):
            // A copy being worked on, readable or damaged, answers for itself. Otherwise the ID is claimed
            // here, before any wait, so a readable copy that arrives while this one is looked up takes it over
            // rather than run beside it: never a "not delivered" for an ID whose dose goes in.
            guard boluses[id] == nil else { return }
            boluses[id] = .received
            nextUnreadableClaim += 1
            unreadableClaims[id] = nextUnreadableClaim
            let claim = nextUnreadableClaim
            Task { await self.unreadable(id, claim: claim) }
        }
    }

    private func bolus(_ p: BolusRequestPayload) async {
        await answer(p)
        // A cancel that came while this was being composed stopped it before the hand-off, asking the pump
        // nothing. But the request may have turned out to be one the pump already has (a resend after a
        // relaunch, an ID in use) or may have (the record unreadable): then that bolus is the pump's to stop.
        // No longer composing from here: a cancel naming it during the follow-up goes to the session as for one
        // handed off.
        let followUp = cancelledBeforeStart.remove(p.requestId) != nil
        let cancelIds = composeCancels.removeValue(forKey: p.requestId) ?? []
        composing.remove(p.requestId)
        if followUp { await cancelIfWithThePump(p.requestId, cancelIds: cancelIds) }
        boluses[p.requestId] = nil
    }

    /// Sends the cancel a request stopped before the hand-off couldn't: to its ledger entry's bolus while that
    /// may be going in, or, when the record can't be read, to whatever runs (nothing can be aimed, and a cancel
    /// that stops insulin is never dropped). An entry with no bolus ID never reached InitiateBolus: nothing of it
    /// is at the pump.
    /// - Parameter cancelIds: the cancels that named this request, each saved as acted once this has.
    private func cancelIfWithThePump(_ requestId: String, cancelIds: [String]) async {
        if let entry = await services.ledgerEntry(key(requestId)) {
            guard entry.mayStillRun(now: now), let bolusId = entry.bolusId else {
                return cancelIds.forEach(cancelActed)
            }
            cancelPump(.bolus(bolusId), cancelIds: cancelIds)
        } else if await services.bolusBlock() == .ledgerUnreadable {
            cancelPump(.whateverRuns, cancelIds: cancelIds)
        } else {
            cancelIds.forEach(cancelActed)
        }
    }

    /// Where a watch's cancel goes. The refusals of the requests it stopped are saved first, so a copy after a
    /// relaunch is refused even if the cancel's own ID was saved as acted.
    /// - With one bolus at a time (no extended bolus may be running: a t:slim, or a Mobi between them), every
    ///   cancel stops whatever runs, as it always has: that is the bolus the user sees going.
    /// - With two that may be going, a cancel is aimed at the request it names, and one naming none stops
    ///   whatever runs. One whose own request isn't at the pump (never arrived, or settled) asks the pump nothing,
    ///   as it would otherwise stop the later part beside it; with the record unreadable nothing can be aimed, and
    ///   it stops whatever runs.
    /// - Either way, a request already handed to the session is stopped by the session at once, before
    ///   InitiateBolus or by its bolus ID, and one still on its way there when it arrives.
    private func routeCancel(_ p: CancelPayload, refusing: [String], wasComposing: Bool, handedOff: Bool) async {
        for id in refusing {
            await services.recordRefusal(key(id), reason: Self.cancelledMessage, confirmations: [])
        }
        guard await services.extendedBolusMayBeRunning(), let id = p.bolusRequestId else {
            cancelPump(.whateverRuns, cancelId: p.requestId)
            // Whatever runs may be nothing yet: the delivery may not have reached the session.
            if handedOff, let id = p.bolusRequestId { cancelPump(.request(key(id)), cancelId: nil) }
            return
        }
        if handedOff { return cancelPump(.request(key(id)), cancelId: p.requestId) }
        // Stopped before its hand-off: `bolus` sends the pump its cancel if it turns out to have a bolus there, and
        // acts for this cancel then.
        if wasComposing { return cancelActed(p.requestId) }
        guard let entry = await services.ledgerEntry(key(id)) else {
            if await services.bolusBlock() == .ledgerUnreadable {
                cancelPump(.whateverRuns, cancelId: p.requestId)
            } else {
                await cancelledNothing(p.requestId)
            }
            return
        }
        guard entry.mayStillRun(now: now) else { return await cancelledNothing(p.requestId) }
        cancelPump(.request(entry.key), cancelId: p.requestId)
    }

    /// A cancel that asked the pump nothing. The status goes again at once, so the watch's "cancelling" ends
    /// with what the phone knows rather than wait out its own timer.
    private func cancelledNothing(_ cancelId: String) async {
        cancelActed(cancelId)
        await refreshStatus()
    }

    /// What a cancel asks of the session.
    enum CancelAsk: Equatable {
        /// Whatever bolus runs (a pass already going keeps its own).
        case whateverRuns
        /// This bolus only.
        case bolus(Int)
        /// This request's bolus only, at whatever stage it is (`PumpSession.cancelBolus(for:)`).
        case request(RemoteBolusLedger.Key)
    }

    /// Asks the session to cancel. While a pass is with the session, the ask waits for it: one for whatever
    /// runs keeps that pass's bolus (a repeat or an impatient second press must never stop the other of two
    /// running), one for a bolus by ID or a start goes to that next.
    private func cancelPump(_ ask: CancelAsk, cancelId: String?) {
        cancelPump(ask, cancelIds: cancelId.map { [$0] } ?? [])
    }

    private func cancelPump(_ ask: CancelAsk, cancelIds: [String]) {
        passCancels.append(contentsOf: cancelIds)
        guard !cancelling else {
            if ask != .whateverRuns || cancelAsks.last != .whateverRuns { cancelAsks.append(ask) }
            return
        }
        cancelling = true
        Task { await self.cancel(first: ask) }
    }

    /// A cancel's request ID is saved once it has acted, so one lost to a relaunch before that is taken again
    /// from a redelivered copy.
    private func cancelActed(_ cancelId: String?) {
        guard let cancelId, let left = unactedCancels[cancelId] else { return }
        guard left <= 1 else {
            unactedCancels[cancelId] = left - 1
            return
        }
        unactedCancels[cancelId] = nil
        saveHandledCancels()
    }

    private func answer(_ p: BolusRequestPayload) async {
        let request = RemoteDoseRequest(v2: p, peerId: peerId, surface: peer.surface)
        let wording = await wording()
        // A resend of a request the ledger has an entry for gets the entry's outcome at once, with no
        // "received" and no pump reads first: after a relaunch a delivered or unknown dose must not show as
        // pending on the watch while the composer reads the pump only to say the same. A different request
        // under a used ID is the composer's to judge, below. One the ledger holds as refused before, perhaps
        // by the phone's last run, gets the same answer again, never a second attempt. One a cancel named
        // before it arrived is refused, but only without an entry: a delivery that started stays its own
        // answer.
        let ledgerUnreadable = await services.bolusBlock() == .ledgerUnreadable
        let entry = await services.ledgerEntry(key(p.requestId))
        if let entry, request.isSameRequest(as: entry.request) {
            await sendEntry(entry, wording)
            await refreshStatus()
            return
        }
        // With the bolus record unreadable, this ID may be one whose dose went in before the phone
        // relaunched: never "Not delivered", and nothing recorded.
        if entry == nil, ledgerUnreadable {
            await answerUnknown(p.requestId, wording.ledgerUnreadableOnRemote)
            return
        }
        if entry == nil {
            if let refusal = await services.ledgerRefusal(key(p.requestId)) {
                await sendRefusal(p.requestId, refusal)
                return
            }
            if cancelledRequests.contains(p.requestId) {
                await refused(p.requestId, Self.cancelledMessage, announce: false)
                return
            }
        }
        // The watch learns at once that the phone has it, so it stops resending.
        await sendOutcome(
            BolusOutcomePayload(
                requestId: p.requestId, outcome: .received, requestedMilliunits: nil, deliveredMilliunits: nil,
                message: nil, sentAt: now))
        let decision = await services.compose(
            request, access: settings.access, remoteSizeLimitUnits: settings.remoteSizeLimitUnits,
            oddCarbs: settings.preferences.oddCarbs)
        switch decision {
        case .refused(.refusedBefore(let reason)):
            if let refusal = await services.ledgerRefusal(key(p.requestId)) {
                await sendRefusal(p.requestId, refusal)
            } else {
                await sendRefusal(p.requestId, reason)
            }
        case .refused(.requestIdReused):
            // Before any other refusal, a cancel included: the ID has an entry, which may have gone in.
            await answerReused(p.requestId, wording)
        case .refused(.blocked(.ledgerUnreadable)):
            await answerUnknown(p.requestId, wording.ledgerUnreadableOnRemote)
        case .refused where cancelledBeforeStart.contains(p.requestId):
            // The user cancelled it first: that's the answer, now and to a copy after a relaunch, which the
            // cancel's record gives.
            await refused(p.requestId, Self.cancelledMessage, announce: false)
        case .refused(let refusal) where !refusal.confirmationKinds.isEmpty:
            // The watch asks the user; that isn't a refusal to announce on the phone.
            await refused(
                p.requestId, refusal.userMessage(wording), confirm: refusal.confirmationKinds, announce: false)
        case .refused(let refusal):
            await refused(p.requestId, refusal.userMessage(wording))
        case .alreadyRecorded(let outcome):
            await sendRecorded(p.requestId, outcome, wording)
        case .deliver(let dose):
            // Checked with no wait before the hand-off, so a cancel is either seen here or reaches the
            // session's delivery.
            composing.remove(p.requestId)
            if cancelledBeforeStart.contains(p.requestId) {
                await refused(p.requestId, Self.cancelledMessage, announce: false)
                break
            }
            switch await services.deliver(dose) {
            case .started(let key, let outcome):
                await sendOutcome(
                    BolusOutcomePayload(
                        requestId: key.requestId, outcome: outcome, requestedUnits: dose.request.totalUnits,
                        sentAt: now, wording: wording))
            case .alreadyRecorded(let outcome):
                await sendRecorded(p.requestId, outcome, wording)
            case .notStarted(.requestIdReused):
                await answerReused(p.requestId, wording)
            case .notStarted(.blocked(.ledgerUnreadable)):
                await answerUnknown(p.requestId, wording.ledgerUnreadableOnRemote)
            case .notStarted(let refusal):
                await refused(p.requestId, Self.message(refusal, wording))
            }
        }
        await refreshStatus()
    }

    /// The ledger already holds an entry under this request ID, for another dose. That entry may have gone
    /// in, so "not delivered", a refusal on record or a "Remote bolus refused" would each tell the user
    /// otherwise; and its own outcome isn't this request's, so "Delivered" would hide that this one wasn't
    /// sent. The watch is told the outcome is unknown, with what to check. Nothing is recorded.
    private func answerReused(_ id: String, _ wording: PumpWording) async {
        hostLog.error("watch request id reused for another dose")
        await answerUnknown(id, wording.requestIdReusedOnRemote)
    }

    /// "Outcome unknown", with what to check: the phone can't say whether this ID's dose went in. Nothing
    /// is recorded and nothing is announced: it isn't a refusal.
    private func answerUnknown(_ id: String, _ message: String) async {
        await sendOutcome(
            BolusOutcomePayload(
                requestId: id, outcome: .unknown, requestedMilliunits: nil, deliveredMilliunits: nil,
                message: message, sentAt: now))
    }

    private func sendEntry(_ entry: RemoteBolusLedger.Entry, _ wording: PumpWording) async {
        await sendOutcome(
            BolusOutcomePayload(
                requestId: entry.key.requestId, outcome: entry.outcome, requestedUnits: entry.request.totalUnits,
                sentAt: now, wording: wording))
    }

    private func answerDuplicate(_ id: String, _ current: OutcomeToken) async {
        if let entry = await services.ledgerEntry(.init(peerId: peerId, requestId: id)) {
            await sendRecorded(id, entry.outcome, await wording())
        } else {
            await sendOutcome(
                BolusOutcomePayload(
                    requestId: id, outcome: current, requestedMilliunits: nil, deliveredMilliunits: nil, message: nil,
                    sentAt: now))
        }
    }

    /// The watch's poll names the request it's waiting on. The phone answers only what it knows: from the
    /// ledger, or "received" while it's being worked on. A request it has never seen gets no answer,
    /// because the message carrying it may still arrive; the watch stops waiting once it would be refused
    /// as too old anyway.
    private func resendOutcome(_ id: String) async {
        if let entry = await services.ledgerEntry(.init(peerId: peerId, requestId: id)) {
            await sendRecorded(id, entry.outcome, await wording())
        } else if let current = boluses[id] {
            await sendOutcome(
                BolusOutcomePayload(
                    requestId: id, outcome: current, requestedMilliunits: nil, deliveredMilliunits: nil, message: nil,
                    sentAt: now))
        } else if let refusal = await services.ledgerRefusal(key(id)) {
            await sendRefusal(id, refusal)
        }
    }

    /// The ID is claimed (`accept`) while this looks up the answer. A readable copy that arrives meanwhile
    /// takes the request over, and this then answers nothing: the readable copy is worked on and answers.
    /// Otherwise the claim becomes this copy's commitment, with no wait between the check and taking it, so
    /// a readable copy from then on is a duplicate and nothing is composed under an ID answered "not
    /// delivered". One accepted before the claim has finished, and left its answer in the ledger, read here.
    private func unreadable(_ id: String, claim: Int) async {
        // The block first: reading it may adopt a record that has just become readable, which the entry and
        // refusal lookups after it then see.
        let ledgerUnreadable = await services.bolusBlock() == .ledgerUnreadable
        let entry = await services.ledgerEntry(key(id))
        let refusal = entry == nil ? await services.ledgerRefusal(key(id)) : nil
        let wording = await wording()
        guard unreadableClaims[id] == claim else { return }
        unreadableClaims[id] = nil
        defer { boluses[id] = nil }
        if let entry {
            await sendEntry(entry, wording)
        } else if let refusal {
            await sendRefusal(id, refusal)
        } else if ledgerUnreadable {
            await answerUnknown(id, wording.ledgerUnreadableOnRemote)
        } else {
            await refused(id, "The phone couldn't read this request. Nothing was delivered — update \(peer.appName).")
        }
    }

    /// - Parameter announce: post the "Remote bolus refused" notification; not for one the user cancelled.
    /// - Parameter confirm: what the watch may ask the user to confirm and send again.
    private func refused(
        _ id: String, _ reason: String, confirm: [DoseConfirmation.Kind] = [], announce: Bool = true
    ) async {
        // In the ledger before the answer goes, so a resend after a relaunch finds it.
        await services.recordRefusal(key(id), reason: reason, confirmations: confirm)
        await sendRefusal(id, reason, confirm: confirm)
        if announce { await services.remoteBolusRefused(requestId: id, reason: reason) }
    }

    /// "Not delivered", with the reason the request was refused for. Not announced: that's `refused`'s, once.
    private func sendRefusal(_ id: String, _ reason: String, confirm: [DoseConfirmation.Kind] = []) async {
        await sendOutcome(.notDelivered(requestId: id, reason: reason, confirm: confirm, sentAt: now))
    }

    /// The same answer as when it was refused.
    private func sendRefusal(_ id: String, _ refusal: RemoteBolusLedger.RemoteRefusal) async {
        await sendRefusal(id, refusal.reason, confirm: refusal.confirmations ?? [])
    }

    private func sendRecorded(_ id: String, _ outcome: BolusOutcome, _ wording: PumpWording) async {
        let entry = await services.ledgerEntry(.init(peerId: peerId, requestId: id))
        await sendOutcome(
            BolusOutcomePayload(
                requestId: id, outcome: outcome, requestedUnits: entry?.request.totalUnits, sentAt: now,
                wording: wording))
    }

    private func sendOutcome(_ payload: BolusOutcomePayload) async {
        if let current = boluses[payload.requestId], current.canMove(to: payload.outcome) {
            boluses[payload.requestId] = payload.outcome
        }
        await submit(.sendResult(.bolusOutcome(payload)))
    }

    private func cancel(first: CancelAsk) async {
        // The bolus a pass is for is the one its first try named: every retry, and a press for whatever runs
        // made meanwhile, goes only to it. With two boluses running, a retry or a repeated press after the first
        // one ended would otherwise stop the other, unasked. An ask for a bolus or a request goes next, with its
        // own retries; one for a request stays aimed at it, so a retry never stops whatever else runs.
        var target = first
        while true {
            var retries = cancelRetries
            var attempt = await ask(target)
            // No definite answer, or no pump to ask: a bolus may still be going in, so it's asked again.
            while attempt.result == .unconfirmed || attempt.result == .notConnected, retries > 0 {
                retries -= 1
                if case .whateverRuns = target, let named = attempt.bolusId { target = .bolus(named) }
                try? await Task.sleep(for: cancelRetryDelay)
                attempt = await ask(target)
            }
            if case .whateverRuns = target, let named = attempt.bolusId { target = .bolus(named) }
            guard !cancelAsks.isEmpty else { break }
            let next = cancelAsks.removeFirst()
            if next != .whateverRuns { target = next }
        }
        // Ended before the refresh's wait, so a press made during it starts a pass rather than join this one.
        cancelling = false
        let acted = passCancels
        passCancels = []
        for id in acted { cancelActed(id) }
        await refreshStatus()
    }

    private func ask(_ target: CancelAsk) async -> (result: CancelResult, bolusId: Int?) {
        switch target {
        case .whateverRuns: await services.cancelBolus(onlyIf: nil)
        case .bolus(let id): await services.cancelBolus(onlyIf: id)
        case .request(let key): await services.cancelBolus(for: key)
        }
    }

    private func dismiss(_ p: DismissPayload) async {
        defer { dismissing.remove(p.requestId) }
        let result: DismissResultToken
        if let alert = alerts.first(where: { StatusComposer.wireId($0.identifier) == p.alertId }) {
            // A remote clears only what the session says can be cleared remotely; the first try on a pump
            // not yet known is the phone's, never a remote's.
            if let pump = alert.pumpAlert, pump.remoteClearOffered {
                // Dismissing an alert that repeats until acknowledged acknowledges it: the user has seen it.
                if alert.repeatsUntilAcknowledged { await services.alertActionTaken(alert, action: .acknowledge) }
                switch await services.dismiss(pump) {
                case .cleared: result = .cleared
                case .refused: result = .refused
                case .unconfirmed: result = .unconfirmed
                case .unsupported: result = .unsupported
                case .notCleared:
                    // A pump acknowledged on Dismiss took it but still lists the alert: it didn't clear, and
                    // there's no pump screen to clear it on. Elsewhere it means this pump doesn't act on a
                    // remote clear.
                    result = await services.pump().0.capabilities.acknowledgesAlertsOnDismiss ? .refused : .unsupported
                }
            } else {
                result = .unsupported
            }
        } else {
            result = .notFound
        }
        let payload = DismissResultPayload(requestId: p.requestId, alertId: p.alertId, result: result)
        // Only a definite answer is kept for a resend; an unconfirmed one may be tried again. Saved before
        // the answer goes, so a copy that reaches a relaunched phone gets it too.
        if result != .unconfirmed {
            dismissResults.append((p.requestId, payload))
            if dismissResults.count > Self.maxDismissResults { dismissResults.removeFirst() }
            saveDismissResults()
        }
        await submit(.sendResult(.dismissResult(payload)))
        await refreshStatus()
    }

    // MARK: An unknown outcome, on a pump with no screen

    /// Reads the pump for the review and answers with it, or with why there's none. The review is kept with
    /// what it showed, for the clear that names it.
    private func review(_ p: ReviewUnknownPayload) async {
        defer { reviewing.remove(p.requestId) }
        let (pump, _) = await services.pump()
        var read: (answer: UnknownReviewPayload.Answer, review: UnknownOutcomeReview?) = (.none(.nothingToReview), nil)
        if pump.capabilities.unknownOutcome != .pumpRecordsThenClearInApp {
            read = (.none(.checkOnPump), nil)
        } else if case .unknownOutcome? = await services.bolusBlock() {
            read = await readReview()
        }
        let payload = UnknownReviewPayload(requestId: p.requestId, answer: read.answer, sentAt: wireEpoch(now))
        reviews.append((p.requestId, payload, read.review))
        if reviews.count > Self.maxReviews { reviews.removeFirst() }
        await submit(.sendResult(.unknownReview(payload)))
    }

    /// The pump read for a review, and what it shows the watch; no review to keep when it can't be shown whole.
    private func readReview() async -> (answer: UnknownReviewPayload.Answer, review: UnknownOutcomeReview?) {
        guard let read = await services.reviewUnknownOutcomes() else { return (.none(.pumpNotRead), nil) }
        // The pump may still be delivering one of them: nothing is cleared, and the watch offers its Cancel.
        guard !read.stillRunning else { return (.none(.bolusRunning), nil) }
        guard read.outcomes.count <= WireLimits.maxReviewOutcomes else { return (.none(.reviewOnPhone), nil) }
        guard let shown = Self.reviewWire(read) else { return (.none(.pumpNotRead), nil) }
        return (.review(shown), read)
    }

    /// Clears the outcomes the named review showed, beside its read, as the phone's own review clears them.
    /// Never from a watch that may not bolus (read-only, bolusing off, or a pump it doesn't bolus), and never
    /// on a pump with its own screen, where the outcome is checked on the pump.
    private func clear(_ p: ClearUnknownPayload) async {
        defer { clearing.remove(p.requestId) }
        let (pump, _) = await services.pump()
        let allowed =
            AccessPolicy.evaluate(.deliverBolus, surface: peer.surface, context: settings.access).allowed
            && pump.capabilities.offersRemoteBolus && pump.capabilities.unknownOutcome == .pumpRecordsThenClearInApp
        let result: ClearUnknownResultToken
        if !allowed {
            result = .refused
        } else if let review = reviews.first(where: { $0.requestId == p.reviewId })?.review {
            result = await services.clearUnknownOutcomes(review) ? .cleared : .stale
        } else {
            result = .stale
        }
        let payload = ClearUnknownResultPayload(requestId: p.requestId, result: result, sentAt: wireEpoch(now))
        clears.append((p.requestId, payload))
        if clears.count > Self.maxReviews { clears.removeFirst() }
        await submit(.sendResult(.clearUnknownResult(payload)))
        await refreshStatus()
    }

    /// The review as the watch is sent it; `nil` when a value can't go on the wire, so it's never shown short.
    static func reviewWire(_ review: UnknownOutcomeReview) -> UnknownReviewPayload.Review? {
        var outcomes: [UnknownReviewPayload.Outcome] = []
        for entry in review.outcomes {
            guard let units = milliunits(entry.request.totalUnits),
                let at = epoch(UnknownOutcomeReview.unknownSince(entry))
            else { return nil }
            outcomes.append(.init(requestedMilliunits: units, at: at))
        }
        var last: UnknownReviewPayload.PumpBolus?
        if let bolus = review.pump.lastBolus {
            // A finished bolus whose amount wasn't read is no review: a zero beside Clear would be false.
            guard let requested = milliunits(bolus.programmedUnits),
                let delivered = bolus.deliveredUnits.flatMap(milliunits), let at = epoch(bolus.startDate)
            else { return nil }
            last = .init(requestedMilliunits: requested, deliveredMilliunits: delivered, at: at)
        }
        var later: UnknownReviewPayload.PumpBolus?
        if let part = review.pump.lastExtendedBolus {
            guard let requested = milliunits(part.programmedUnits),
                let delivered = part.deliveredUnits.flatMap(milliunits), let at = epoch(part.endDate)
            else { return nil }
            later = .init(requestedMilliunits: requested, deliveredMilliunits: delivered, at: at)
        }
        guard !outcomes.isEmpty, let iob = milliunits(review.pump.insulinOnBoardUnits),
            let readAt = epoch(review.pump.readAt)
        else { return nil }
        return .init(
            readAt: readAt, outcomes: outcomes, lastBolus: last, lastExtended: later, insulinOnBoardMilliunits: iob)
    }

    /// - Parameter after: the watch holds the chart up to then, and is sent only what came after. If that is more than
    ///   one message holds, or a time that makes no sense, it gets the whole chart.
    private func sendHistory(after: Int?) async {
        let readings = await services.glucoseHistory(since: now.addingTimeInterval(-Self.historySpan))
        let points = readings.compactMap { r in epoch(r.date).map { HistoryPayload.Point(at: $0, mgdl: r.mgdl) } }
            .filter { (0...WireLimits.maxGlucose).contains($0.mgdl) }
        // One point per time, so the watch's strictly increasing check holds.
        var seen = Set<Int>()
        let unique = points.sorted { $0.at > $1.at }.filter { seen.insert($0.at).inserted }
        var history = HistoryPayload.newest(unique, sentAt: wireEpoch(now))
        if let after, after <= history.sentAt {
            let missed = unique.filter { $0.at > after }
            if missed.count < WireLimits.maxHistoryPoints {
                history = .newest(missed, sentAt: history.sentAt)
                history.after = after
            }
        }
        await submit(.setHistory(history))
    }

    // MARK: Status

    private func refreshStatus() async {
        statusTicket += 1
        let ticket = statusTicket
        let (pump, provenance) = await services.pump()
        let block = await services.bolusBlock()
        let autoCorrection = await services.lastAutoCorrection()
        let historyBolus = await services.lastHistoryBolus()
        let extended = await services.extendedInFlight()
        // A refresh that started later has already sent a newer snapshot.
        guard ticket == statusTicket else { return }
        let status = StatusComposer.compose(
            StatusInputs(
                pump: pump, glucoseProvenance: provenance, access: settings.access, bolusBlock: block, alerts: alerts,
                lastAutoCorrection: autoCorrection, historyBolus: historyBolus, configRevision: config.revision,
                remoteSizeLimitUnits: settings.remoteSizeLimitUnits, now: now, missedMealPrefill: missedMealPrefill,
                extendedInFlight: extended, watchHandlesNoScreenPump: watchHandlesNoScreenPump,
                freshness: settings.freshness, surface: peer.surface))
        // Nothing the watch would see changed: leave the one already queued or delivered.
        var unchanged = status
        unchanged.sentAt = lastStatus?.sentAt ?? status.sentAt
        guard unchanged != lastStatus else { return }
        lastStatus = status
        await submit(.setStatus(status))
    }

    private var now: Date { clock() }

    /// The words for the connected pump, so a pump with no screen is never sent to its screen.
    private func wording() async -> PumpWording { PumpWording(await services.pump().0.capabilities) }

    /// A save that fails still lets the cancel go: only a copy arriving after a relaunch would be acted on again.
    private func saveHandledCancels() {
        do { try cancelStore?.save(handledCancels.filter { unactedCancels[$0] == nil }) } catch {
            hostLog.error("watch cancels not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// A save that fails still lets the answer go: it's true, and only a copy arriving after a relaunch would
    /// be judged again.
    private func saveDismissResults() {
        do { try dismissStore?.save(dismissResults.map(\.payload)) } catch {
            hostLog.error("watch dismiss results not saved: \(String(describing: error), privacy: .public)")
        }
    }

    private func key(_ requestId: String) -> RemoteBolusLedger.Key { .init(peerId: peerId, requestId: requestId) }

    private func submit(_ input: WatchLinkInput) async {
        let link = link
        await MainActor.run { link.submit(input) }
    }

    /// For tests: how long a cancel waits before it's tried again.
    func setCancelRetryDelay(_ delay: Duration) { cancelRetryDelay = delay }
    func setCancelRetries(_ retries: Int) { cancelRetries = retries }

    public static let cancelledMessage = "Cancelled before it started. Nothing was delivered."
    /// A request while the bolus record can't be read: its ID may be one whose dose went in. For a pump with
    /// its own screen; the host words it for the pump connected.
    public static let ledgerUnreadableMessage = PumpWording.ownScreen.ledgerUnreadableOnRemote
    /// A request under an ID already used for another dose: that one may have gone in, and this one wasn't sent.
    public static let reusedIdMessage = PumpWording.ownScreen.requestIdReusedOnRemote

    /// The session's refusal in the words a remote shows, `wording`'s for the pump.
    public static func message(_ refusal: DeliveryRefusal, _ wording: PumpWording = .ownScreen) -> String {
        switch refusal {
        case .notConnected: return "Pump not connected."
        case .pumpNotTrusted: return PumpWording.notThePairedPump() + "."
        case .blocked(let block): return block.userMessage(wording)
        case .requestIdReused: return DoseRefusal.requestIdReused.userMessage
        case .notRecorded: return "The phone couldn't record the bolus, so it wasn't started."
        case .invalidDose: return DoseRefusal.invalidAmount.userMessage
        case .extendedNotOffered: return DoseRefusal.extendedBolus(.notOffered).userMessage
        case .pumpBusy: return "Another change to the pump is under way, so nothing was sent. Try again in a moment."
        }
    }
}

extension BolusOutcomePayload {
    fileprivate init(
        requestId: String, outcome: BolusOutcome, requestedUnits: Double?, sentAt: Date, wording: PumpWording
    ) {
        self.init(
            requestId: requestId, outcome: outcome, requestedUnits: requestedUnits, sentAt: wireEpoch(sentAt),
            wording: wording)
    }

    fileprivate static func notDelivered(
        requestId: String, reason: String, confirm: [DoseConfirmation.Kind], sentAt: Date
    ) -> BolusOutcomePayload {
        .notDelivered(requestId: requestId, reason: reason, confirm: confirm, sentAt: wireEpoch(sentAt))
    }

    fileprivate init(
        requestId: String, outcome: OutcomeToken, requestedMilliunits: Int?, deliveredMilliunits: Int?,
        message: String?, sentAt: Date
    ) {
        self.init(
            requestId: requestId, outcome: outcome, requestedMilliunits: requestedMilliunits,
            deliveredMilliunits: deliveredMilliunits, message: message, sentAt: wireEpoch(sentAt))
    }
}
