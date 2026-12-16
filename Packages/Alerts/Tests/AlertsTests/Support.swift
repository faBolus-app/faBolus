import Foundation
import faBolusCore

@testable import Alerts

/// The ledger in memory, as a file store would hold it between launches.
final class MemoryLedgerStore: RemoteBolusLedgerPersisting, @unchecked Sendable {
    // @unchecked Sendable: tests touch it from the ledger actor and the test, never at once.
    var saved: RemoteBolusLedger?
    var corrupt = false
    init(_ ledger: RemoteBolusLedger? = nil) { saved = ledger }
    func loadOutcome() -> RemoteBolusLedgerStore.LoadOutcome {
        .init(ledger: corrupt ? RemoteBolusLedger() : (saved ?? RemoteBolusLedger()), failedClosed: corrupt)
    }
    func save(_ ledger: RemoteBolusLedger) throws { saved = ledger }
}

/// The alert state and policy in memory, surviving a "relaunch" (a new coordinator on the same store).
final class MemoryAlertStore: AlertPersisting, @unchecked Sendable {
    // @unchecked Sendable: guarded by `lock`.
    private let lock = NSLock()
    private var state: AlertEngine.State?
    private var policy: AlertPolicy?
    /// Every state saved, in order, so a test can look at what was on disk before an effect ran.
    private(set) var history: [AlertEngine.State] = []

    /// The state file is there but can't be read, as before the first unlock.
    var locked: Bool {
        get { lock.withLock { isLocked } }
        set { lock.withLock { isLocked = newValue } }
    }
    private var isLocked = false
    /// The state file is there but can't be decoded.
    var corrupt: Bool {
        get { lock.withLock { isCorrupt } }
        set { lock.withLock { isCorrupt = newValue } }
    }
    private var isCorrupt = false

    func loadState() -> AlertEngine.State? { lock.withLock { isLocked ? nil : state } }
    func loadStateOutcome() -> AlertStateLoad {
        lock.withLock {
            if isLocked { return .notYetReadable }
            if isCorrupt { return .none }
            return state.map(AlertStateLoad.loaded) ?? .none
        }
    }
    func saveState(_ state: AlertEngine.State) throws {
        try lock.withLock {
            // A protected file can't be written before the first unlock either.
            if isLocked { throw CocoaError(.fileWriteNoPermission) }
            self.state = state
            history.append(state)
        }
    }
    func loadPolicy() -> AlertPolicy? { lock.withLock { policy } }
    func savePolicy(_ policy: AlertPolicy) throws { lock.withLock { self.policy = policy } }
    var savedState: AlertEngine.State? { lock.withLock { state } }
}

/// The notification center, recorded. `held` is what it holds by identifier (pending or delivered).
actor FakeScheduler: NotificationScheduling {
    enum Call: Equatable {
        case add(AlertRequest)
        case remove([String])
        case removeAll
    }
    private(set) var calls: [Call] = []
    private(set) var held: [String: AlertRequest] = [:]
    var permissionValue = NotificationPermission(authorization: .authorized, alerts: .enabled, timeSensitive: .enabled)
    /// Called with each add before it is recorded, to look at the store at that moment.
    var onAdd: (@Sendable (AlertRequest) -> Void)?

    /// Refuse every add, as iOS does when notifications aren't allowed.
    private(set) var refuseAdds = false
    func setRefuseAdds(_ value: Bool) { refuseAdds = value }
    struct NotAllowed: Error {}

    func add(_ request: AlertRequest, now: Date) async throws {
        if refuseAdds { throw NotAllowed() }
        onAdd?(request)
        calls.append(.add(request))
        held[request.identifier] = request
    }
    /// How long a remove takes, to let other work interleave as with the real center.
    var removeDelay: Duration?
    func setRemoveDelay(_ value: Duration?) { removeDelay = value }

    func remove(identifiers: [String]) async {
        if let removeDelay { try? await Task.sleep(for: removeDelay) }
        calls.append(.remove(identifiers))
        for id in identifiers { held[id] = nil }
    }
    private(set) var removedAll = 0
    func removeAll() async {
        removedAll += 1
        calls.append(.removeAll)
        held = [:]
    }
    /// Notifications the OS holds before the app runs (left by an earlier app or process).
    func preload(_ request: AlertRequest) { held[request.identifier] = request }
    func permission() async -> NotificationPermission { permissionValue }

    func setPermission(_ value: NotificationPermission) { permissionValue = value }
    func setOnAdd(_ hook: (@Sendable (AlertRequest) -> Void)?) { onAdd = hook }
    func clearCalls() { calls = [] }
    var adds: [AlertRequest] {
        calls.compactMap {
            if case .add(let r) = $0 { return r }
            return nil
        }
    }
    var removed: [String] {
        calls.flatMap {
            if case .remove(let ids) = $0 { return ids }
            return []
        }
    }
}

/// The alarms past notifications, recorded: what is sounding, by identifier and channel.
actor FakeAlarms: AlarmSounding {
    nonisolated let canPlaySound: Bool
    private(set) var sounding: [String: AlarmChannel] = [:]
    private(set) var stopped: [String] = []
    private(set) var started: [AlertRequest] = []
    var alarmAuthorization: NotificationPermission.Alarms
    private(set) var requests = 0

    init(canPlaySound: Bool = true, authorization: NotificationPermission.Alarms = .authorized) {
        self.canPlaySound = canPlaySound
        alarmAuthorization = authorization
    }

    func authorization() async -> NotificationPermission.Alarms { alarmAuthorization }
    func setAuthorization(_ value: NotificationPermission.Alarms) { alarmAuthorization = value }
    func requestAuthorization() async {
        requests += 1
        if alarmAuthorization == .notDetermined { alarmAuthorization = .authorized }
    }
    func start(_ request: AlertRequest, now: Date) async {
        started.append(request)
        sounding[request.identifier] = request.channel
    }
    func stop(identifiers: [String]) async {
        for id in identifiers where sounding[id] != nil {
            sounding[id] = nil
            stopped.append(id)
        }
    }
    func stopAll() async {
        stopped += sounding.keys.sorted()
        sounding = [:]
    }
    func clear() {
        started = []
        stopped = []
    }
}

/// A clock the test moves.
final class TestClock: @unchecked Sendable {
    // @unchecked Sendable: guarded by `lock`.
    private let lock = NSLock()
    private var current: Date
    private var elapsed = 0.0
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }
    var now: Date { lock.withLock { current } }
    /// The monotonic time, which `set(by:)` doesn't move.
    var uptime: Double { lock.withLock { elapsed } }
    func advance(_ seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
            elapsed += seconds
        }
    }
    /// The phone's clock set by hand: the wall clock moves, time doesn't pass.
    func set(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

enum Fixtures {
    static func request(_ peer: String = "garmin", _ id: String = "r1", units: Double = 2) -> DoseRequest {
        let origin: DoseRequest.Origin =
            peer == DoseRequest.Origin.phonePeerId
            ? .phone : .remote(peerId: peer, sentAt: Date(timeIntervalSince1970: 1_800_000_000))
        return DoseRequest(id: id, origin: origin, shape: .now(units: units))
    }

    /// A ledger with one bolus at `outcome`, reached the way the session gets there.
    static func ledger(
        _ outcome: BolusOutcome, request: DoseRequest = request(), confirmed: Bool = false, at now: Date
    ) -> RemoteBolusLedger {
        var ledger = RemoteBolusLedger()
        _ = ledger.begin(request, now: now)
        let key = request.ledgerKey
        switch outcome {
        case .requested:
            break
        case .refused(let reason):
            ledger.markRefused(key, reason: reason, now: now)
        case .failed(let reason):
            ledger.markFailed(key, reason: reason, now: now)
        default:
            ledger.markAccepted(key, bolusId: 7, pumpKey: "pump", pumpClock: 100, now: now)
            if outcome == .accepted { break }
            switch outcome {
            case .delivering: ledger.markDelivering(key, now: now)
            case .delivered(let units): ledger.markDelivered(key, units: units, now: now)
            case .unknown:
                ledger.markUnknown(key, now: now)
                if confirmed { ledger.confirmOnPump(key, now: now) }
            default: break
            }
        }
        return ledger
    }
}

/// A coordinator with its fakes, and a way to feed it pump events.
struct Harness {
    let store: MemoryAlertStore
    let ledgerStore: MemoryLedgerStore
    let ledger: DurableBolusLedger
    let scheduler: FakeScheduler
    let alarms: FakeAlarms?
    let clock: TestClock
    let coordinator: AlertCoordinator
    let events: AsyncStream<PumpEvent>.Continuation

    /// Launch: a new coordinator over `store` and `ledgerStore`, as a relaunched process builds it.
    ///   - alarms: the alarms that sound past notifications; with them the coordinator posts through an
    ///     `AlarmingScheduler` over `scheduler`.
    static func launch(
        store: MemoryAlertStore = MemoryAlertStore(), ledgerStore: MemoryLedgerStore = MemoryLedgerStore(),
        scheduler: FakeScheduler = FakeScheduler(), alarms: FakeAlarms? = nil, clock: TestClock = TestClock(),
        pumpPaired: Bool = false, reportNoBackup: Bool = true, before: (AlertCoordinator) async -> Void = { _ in }
    ) async -> Harness {
        let ledger = DurableBolusLedger(store: ledgerStore, now: clock.now)
        let posting: any NotificationScheduling =
            alarms.map { AlarmingScheduler(notifications: scheduler, alarms: $0) } ?? scheduler
        let coordinator = AlertCoordinator(
            store: store, scheduler: posting, ledger: ledger, tickInterval: nil, clock: { clock.now },
            uptime: { clock.uptime })
        let (stream, continuation) = AsyncStream<PumpEvent>.makeStream()
        await before(coordinator)
        await coordinator.start(events: stream, pumpPaired: pumpPaired)
        // As the app does at launch when no backup source is configured.
        if reportNoBackup { await coordinator.backupGlucoseChanged(nil) }
        return Harness(
            store: store, ledgerStore: ledgerStore, ledger: ledger, scheduler: scheduler, alarms: alarms, clock: clock,
            coordinator: coordinator, events: continuation)
    }

    /// Hand an event to the coordinator and wait until it has handled it and drained.
    func send(_ event: PumpEvent) async {
        await coordinator.receive(event)
    }

    /// The same process relaunched: the stores (and the OS's notifications) survive, nothing else.
    func relaunch(reportNoBackup: Bool = true) async -> Harness {
        events.finish()
        await coordinator.stop()
        return await Harness.launch(
            store: store, ledgerStore: ledgerStore, scheduler: scheduler, alarms: alarms, clock: clock,
            reportNoBackup: reportNoBackup)
    }
}
