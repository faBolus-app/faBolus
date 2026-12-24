import Alerts
import Foundation
import PumpSession
import RemoteProtocol
import Testing
import WatchLink
@testable import faBolusCore

@testable import RemoteHost

/// The host's services, scripted. Records every call.
actor FakeServices: RemoteHostServices {
    /// Refusals go to a real ledger, so a relaunch can read them back from its store.
    let refusalLedger: DurableBolusLedger
    init(ledgerStore: sending (any RemoteBolusLedgerPersisting)? = nil) {
        refusalLedger = DurableBolusLedger(store: ledgerStore, now: HostRig.now)
    }

    var state = PumpState()
    var block: BolusBlock?
    var entries: [RemoteBolusLedger.Key: RemoteBolusLedger.Entry] = [:]
    var decision: RemoteDoseDecision = .refused(.noDoseSpecified)
    var delivery: DeliveryResult?
    var dismissOutcome: DismissOutcome = .cleared
    var history: [faBolusCore.GlucoseReading] = []
    var autoCorrection: Date?
    var historyBolus: RecordedBolus?
    /// The states successive `pump()` calls return, each held until its gate opens, so overlapping refreshes
    /// can be made to finish out of order.
    var pumpScript: [(gate: Gate?, state: PumpState)] = []
    /// Calls made so far, of any kind: `HostRig.settle` watches it to see whether the host is still working.
    var calls = 0

    var composed: [RemoteDoseRequest] = []
    /// The Tia mode rule each compose was asked to apply.
    var composedOddCarbs: [OddCarbs?] = []
    var delivered: [ComposedDose] = []
    var cancels = 0
    var dismissed: [PumpAlert] = []
    var refusals: [String] = []
    var glucoseRefreshes = 0

    func set(state: PumpState) { self.state = state }
    /// Holds the next compose until the test opens it.
    var composeGate: Gate?
    func set(composeGate: Gate?) { self.composeGate = composeGate }
    func set(decision: RemoteDoseDecision, delivery: DeliveryResult? = nil) {
        self.decision = decision
        self.delivery = delivery
    }
    func set(entry: RemoteBolusLedger.Entry) { entries[entry.key] = entry }
    func set(dismissOutcome: DismissOutcome) { self.dismissOutcome = dismissOutcome }
    func set(block: BolusBlock?) { self.block = block }
    func set(history: [faBolusCore.GlucoseReading]) { self.history = history }

    func set(pumpScript: [(gate: Gate?, state: PumpState)]) { self.pumpScript = pumpScript }
    func pump() async -> (PumpState, GlucoseProvenance) {
        calls += 1
        guard !pumpScript.isEmpty else { return (state, .pump) }
        let next = pumpScript.removeFirst()
        await next.gate?.wait()
        return (next.state, .pump)
    }
    func bolusBlock() async -> BolusBlock? {
        calls += 1
        return block
    }
    /// Lookups that find no entry before the set ones show, as when another copy records it meanwhile.
    var entryHiddenLookups = 0
    func set(entryHiddenLookups: Int) { self.entryHiddenLookups = entryHiddenLookups }
    func ledgerEntry(_ key: RemoteBolusLedger.Key) async -> RemoteBolusLedger.Entry? {
        calls += 1
        guard entryHiddenLookups == 0 else {
            entryHiddenLookups -= 1
            return nil
        }
        return entries[key]
    }
    func compose(
        _ request: RemoteDoseRequest, access: AccessPolicy.AccessContext, remoteSizeLimitUnits: Double?,
        oddCarbs: OddCarbs?
    ) async -> RemoteDoseDecision {
        calls += 1
        composed.append(request)
        composedOddCarbs.append(oddCarbs)
        if let gate = composeGate {
            composeGate = nil
            await gate.wait()
        }
        return decision
    }
    /// Holds the next delivery's start until the test opens it, and the entry the ledger then holds for it (its
    /// bolus ID recorded).
    var deliverGate: Gate?
    var deliveredEntry: RemoteBolusLedger.Entry?
    func set(deliverGate: Gate?, entry: RemoteBolusLedger.Entry?) {
        self.deliverGate = deliverGate
        deliveredEntry = entry
    }
    /// The delivery with the session, before InitiateBolus: a cancel for its request stops it there, as the
    /// session's does.
    var startingKey: RemoteBolusLedger.Key?
    var stoppedBeforeStart: [RemoteBolusLedger.Key] = []
    func deliver(_ dose: ComposedDose) async -> DeliveryResult {
        calls += 1
        delivered.append(dose)
        let key = dose.request.ledgerKey
        startingKey = key
        if let gate = deliverGate {
            deliverGate = nil
            await gate.wait()
        }
        startingKey = nil
        if stoppedBeforeStart.contains(key) {
            return .started(key, .failed(reason: "Cancelled before the bolus was sent."))
        }
        if let entry = deliveredEntry { entries[entry.key] = entry }
        return delivery ?? .notStarted(.notConnected)
    }
    /// Holds the next cancel with the session until the test opens it.
    var cancelGate: Gate?
    func set(cancelGate: Gate?) { self.cancelGate = cancelGate }
    private func holdCancel() async {
        guard let gate = cancelGate else { return }
        cancelGate = nil
        await gate.wait()
    }
    /// What successive cancels answer; `.cancelled` once it runs out.
    var cancelResults: [CancelResult] = []
    func set(cancelResults: [CancelResult]) { self.cancelResults = cancelResults }
    /// The bolus each cancel names when it is asked for none.
    var cancelNames: Int?
    func set(cancelNames: Int?) { self.cancelNames = cancelNames }
    /// The bolus each cancel was asked for, in order.
    var cancelTargets: [Int?] = []
    func cancelBolus(onlyIf expected: Int?) async -> (result: CancelResult, bolusId: Int?) {
        calls += 1
        cancels += 1
        cancelTargets.append(expected)
        await holdCancel()
        return (cancelResults.isEmpty ? .cancelled : cancelResults.removeFirst(), expected ?? cancelNames)
    }
    /// The requests each keyed cancel was for, in order.
    var keyedCancels: [String] = []
    /// What successive keyed cancels answer before looking at anything, as a pump that can't be reached does.
    var keyedResults: [CancelResult] = []
    func set(keyedResults: [CancelResult]) { self.keyedResults = keyedResults }
    /// As the session's: a delivery still starting is stopped there; an entry that may still run is cancelled by
    /// its bolus ID; one that can't sends nothing, as does one with no bolus ID (the session's answer when the
    /// pump reports no bolus all now); a request not seen yet is stopped when it comes. Never whatever runs.
    func cancelBolus(for key: RemoteBolusLedger.Key) async -> (result: CancelResult, bolusId: Int?) {
        calls += 1
        keyedCancels.append(key.requestId)
        if !keyedResults.isEmpty {
            await holdCancel()
            return (keyedResults.removeFirst(), nil)
        }
        if startingKey == key {
            stoppedBeforeStart.append(key)
            return (.stoppedBeforeStart, nil)
        }
        guard let entry = entries[key] else {
            stoppedBeforeStart.append(key)
            return (.stoppedBeforeStart, nil)
        }
        guard entry.mayStillRun(now: HostRig.now), let bolusId = entry.bolusId else { return (.noBolus, nil) }
        return await cancelBolus(onlyIf: bolusId)
    }
    func dismiss(_ alert: PumpAlert) async -> DismissOutcome {
        calls += 1
        dismissed.append(alert)
        return dismissOutcome
    }
    var alertActions: [(id: String, action: AlertActionToken)] = []
    func alertActionTaken(_ alert: ActiveAlert, action: AlertActionToken) async {
        calls += 1
        alertActions.append((alert.identifier, action))
    }
    var userInteractions = 0
    func userInteraction() async {
        calls += 1
        userInteractions += 1
    }
    func refreshGlucose() async {
        calls += 1
        glucoseRefreshes += 1
    }
    func glucoseHistory(since: Date) async -> [faBolusCore.GlucoseReading] {
        calls += 1
        return history.filter { $0.date >= since }
    }
    func set(autoCorrection: Date?) { self.autoCorrection = autoCorrection }
    func lastAutoCorrection() async -> Date? {
        calls += 1
        return autoCorrection
    }
    func set(historyBolus: RecordedBolus?) { self.historyBolus = historyBolus }
    func lastHistoryBolus() async -> RecordedBolus? {
        calls += 1
        return historyBolus
    }
    func remoteBolusRefused(requestId: String, reason: String) async {
        calls += 1
        refusals.append(requestId)
    }
    /// Holds the next refusal lookup until the test opens it.
    var refusalLookupGate: Gate?
    func set(refusalLookupGate: Gate?) { self.refusalLookupGate = refusalLookupGate }
    /// Refusal lookups begun, and those answered.
    var refusalLookups = 0
    var refusalLookupsAnswered = 0
    func ledgerRefusal(_ key: RemoteBolusLedger.Key) async -> RemoteBolusLedger.RemoteRefusal? {
        calls += 1
        refusalLookups += 1
        defer { refusalLookupsAnswered += 1 }
        if let gate = refusalLookupGate {
            refusalLookupGate = nil
            await gate.wait()
        }
        return await refusalLedger.ledger.remoteRefusal(key)
    }
    func recordRefusal(_ key: RemoteBolusLedger.Key, reason: String, confirmations: [DoseConfirmation.Kind]) async {
        calls += 1
        _ = try? await refusalLedger.recordRemoteRefusal(
            key, reason: reason, confirmations: confirmations, now: HostRig.now)
    }
    var extended: RemoteBolusLedger.Entry?
    func set(extended: RemoteBolusLedger.Entry?) { self.extended = extended }
    func extendedInFlight() async -> RemoteBolusLedger.Entry? {
        calls += 1
        return extended
    }
    /// Whether an extended bolus may still be running; by default, whether one is in flight.
    var mayRun: Bool?
    func set(mayRun: Bool?) { self.mayRun = mayRun }
    func extendedBolusMayBeRunning() async -> Bool {
        calls += 1
        return mayRun ?? (extended != nil)
    }
    /// What successive reviews read; none once it runs out.
    var reviewReads: [UnknownOutcomeReview?] = []
    var reviewsRead = 0
    func set(reviewReads: [UnknownOutcomeReview?]) { self.reviewReads = reviewReads }
    func reviewUnknownOutcomes() async -> UnknownOutcomeReview? {
        calls += 1
        reviewsRead += 1
        return reviewReads.isEmpty ? nil : reviewReads.removeFirst()
    }
    /// What a clear answers, and the reviews cleared.
    var clearAnswer = true
    var cleared: [UnknownOutcomeReview] = []
    func set(clearAnswer: Bool) { self.clearAnswer = clearAnswer }
    func clearUnknownOutcomes(_ review: UnknownOutcomeReview) async -> Bool {
        calls += 1
        cleared.append(review)
        return clearAnswer
    }
}

@MainActor
final class Transport: WatchTransport {
    var handler: (@MainActor (WatchTransportEvent) -> Void)?
    var sent: [WireValue] = []
    /// Sends reported complete.
    private(set) var completed = 0
    /// Records each dismiss result as it goes, for tests that check what came first.
    var log: OrderLog?
    func start(_ handler: @escaping @MainActor (WatchTransportEvent) -> Void) { self.handler = handler }
    func transmit(_ message: WireValue, send: Int) {
        sent.append(message)
        if let log, case .message(.dismissResult(let p)) = RemoteMessage.receive(message) {
            log.append("sent \(p.requestId)")
        }
        // A watch that takes everything at once.
        let handler = handler
        Task { @MainActor in
            completed += 1
            handler?(.sendCompleted(send: send, .delivered))
        }
    }
    func probeAppStatus(probe: Int) {}
    func reregister() {}

    var messages: [RemoteMessage] {
        sent.compactMap { if case .message(let m) = RemoteMessage.receive($0) { return m } else { return nil } }
    }
    var outcomes: [BolusOutcomePayload] {
        messages.compactMap { if case .bolusOutcome(let p) = $0 { return p } else { return nil } }
    }
    var dismissResults: [DismissResultPayload] {
        messages.compactMap { if case .dismissResult(let p) = $0 { return p } else { return nil } }
    }
    var statuses: [StatusPayload] {
        messages.compactMap { if case .status(let p) = $0 { return p } else { return nil } }
    }
    var configs: [WatchConfig] {
        messages.compactMap { if case .config(let p) = $0 { return p } else { return nil } }
    }
}

final class TestClock: WatchLinkClock {
    var now: LinkSeconds = 0
    var epoch: Int?
    func schedule(after seconds: LinkSeconds, _ action: @escaping @MainActor () -> Void) -> any WatchLinkTimer {
        Never()
    }
    final class Never: WatchLinkTimer { func cancel() {} }
}

/// A host over a real link and a watch that receives everything.
@MainActor
struct HostRig {
    let services: FakeServices
    let transport = Transport()
    let link: WatchLink
    let host: RemoteHost
    nonisolated static let now = Date(timeIntervalSince1970: TimeInterval(GoldenFixtures.now))

    init(
        settings: RemoteSettings = HostRig.settings(), services: FakeServices = FakeServices(),
        peer: RemotePeer = .watch,
        dismissResults: (any DismissResultPersisting)? = nil, handledCancels: (any HandledCancelPersisting)? = nil
    ) {
        self.services = services
        link = WatchLink(transport: transport, clock: TestClock(), jitter: { 0 })
        host = RemoteHost(
            link: link, services: services, settings: settings, peer: peer, dismissResults: dismissResults,
            handledCancels: handledCancels, clock: { HostRig.now })
    }

    static func settings(readOnly: Bool = false, enabled: Bool = true) -> RemoteSettings {
        let prefs = WatchPreferences()
        return RemoteSettings(
            access: .init(
                phoneReadOnly: false, remotesReadOnly: readOnly, capabilities: .tslimX2, garminBolusEnabled: enabled),
            remoteSizeLimitUnits: nil, preferences: prefs)
    }

    func start() async {
        link.start()
        transport.handler?(.paired(true))
        transport.handler?(.deviceStatus(.connected))
        transport.handler?(.characteristicsDiscovered)
        await host.start()
        await settle()
    }

    func receive(_ message: RemoteMessage) async {
        transport.handler?(.received(message.wire))
        await settle()
    }

    func receive(fixture name: String) async {
        transport.handler?(.received(GoldenFixtures.fixtures.first { $0.name == name }!.wire))
        await settle()
    }

    /// Lets the host, the link and the services finish what they're doing, up to anything a gate or a timer
    /// holds: returns once many turns in a row have moved nothing.
    ///
    /// A turn isn't a count of yields, which a loaded machine can spend while a thread doing the host's work
    /// waits for a processor. It goes through each actor the work runs on, behind what that one has queued, so
    /// a slow machine only makes it take longer.
    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        var last: Steps?
        var still = 0
        for _ in 0..<20_000 {
            await Task.yield()
            let steps = await steps()
            still = steps == last ? still + 1 : 0
            if still == 50 { return }
            last = steps
        }
        Issue.record("never settled", sourceLocation: sourceLocation)
    }

    /// What changes with each step of the host's work: a service call, a message sent, a send completed.
    private struct Steps: Equatable {
        var calls: Int
        var sent: Int
        var completed: Int
    }

    private func steps() async -> Steps {
        _ = await host.cancelRetries
        _ = await services.refusalLedger.ledger
        let calls = await services.calls
        return Steps(calls: calls, sent: transport.sent.count, completed: transport.completed)
    }

    /// Waits until `condition` holds, up to 5 s, for a step the test can see the end of only by its effect.
    /// Not a fixed time, so a loaded machine only makes it slower.
    func wait(until condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation)
        async
    {
        for _ in 0..<500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
            await settle()
        }
        Issue.record("timed out waiting", sourceLocation: sourceLocation)
    }
}

/// Holds a scripted service call until the test opens it, so a test sets the order of overlapping requests
/// rather than racing timers. On the main actor, so opening one queues the held call before the test goes on.
@MainActor
final class Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    nonisolated init() {}

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

func bolus(_ id: String, units mU: Int = 2000, sentAt: Int = GoldenFixtures.now - 5) -> RemoteMessage {
    .bolus(
        BolusRequestPayload(
            requestId: id, sentAt: sentAt, amount: .units(milliunits: mU), glucoseMgdl: nil, includeStaleGlucose: false)
    )
}

/// A ledger entry that has reached `delivered` or `failed`, through the ledger's own moves.
func entry(_ id: String, delivered: Double?, units: Double = 2) -> RemoteBolusLedger.Entry {
    var ledger = RemoteBolusLedger()
    let request = DoseRequest(
        id: id, origin: .remote(peerId: "garmin", sentAt: HostRig.now), shape: .now(units: units), carbsGrams: nil,
        bgMgdl: nil)
    _ = ledger.begin(request, usedIncludedStaleBG: false, now: HostRig.now)
    if let delivered {
        _ = ledger.markAccepted(request.ledgerKey, bolusId: 7, pumpKey: "p", pumpClock: nil, now: HostRig.now)
        _ = ledger.markDelivered(request.ledgerKey, units: delivered, now: HostRig.now)
    } else {
        _ = ledger.markFailed(request.ledgerKey, reason: "Pump not connected.", now: HostRig.now)
    }
    return ledger.entry(request.ledgerKey)!
}

func composed(_ id: String, units: Double = 2) -> ComposedDose {
    ComposedDose(
        request: DoseRequest(
            id: id, origin: .remote(peerId: "garmin", sentAt: HostRig.now), shape: .now(units: units), carbsGrams: nil,
            bgMgdl: nil), calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
        usedIncludedStaleGlucose: false, notices: [])
}

/// A version 2 bolus request whose payload can't be read (a fractional milliunit count), naming `id`.
func damagedBolus(_ id: String) -> WireValue {
    .object([
        "version": .int(2), "kind": .string("bolus"),
        "payload": .object(["requestId": .string(id), "mode": .string("units"), "mU": .double(2.5)])
    ])
}
