import Foundation
import PumpScript
import TandemBLE
import TandemLink
import TandemMessages
import Testing
@testable import faBolusCore

@testable import PumpSession

/// The ledger in memory, with saves that fail on demand.
final class MemoryLedgerStore: RemoteBolusLedgerPersisting, @unchecked Sendable {
    // @unchecked Sendable: tests touch it from the ledger actor and the test, never at once.
    var saved: RemoteBolusLedger?
    var saveCount = 0
    /// Fail every save from this one on (1-based); nil never fails.
    var failFromSave: Int?
    /// Fail only these saves (1-based).
    var failSaves: Set<Int> = []
    var corrupt = false

    init(_ ledger: RemoteBolusLedger? = nil) { saved = ledger }

    func loadOutcome() -> RemoteBolusLedgerStore.LoadOutcome {
        .init(ledger: saved ?? RemoteBolusLedger(), failedClosed: corrupt)
    }

    func save(_ ledger: RemoteBolusLedger) throws {
        saveCount += 1
        if failSaves.contains(saveCount) || failFromSave.map({ saveCount >= $0 }) == true {
            throw CocoaError(.fileWriteUnknown)
        }
        saved = ledger
    }
}

final class MemorySecrets: SecretStore, @unchecked Sendable {
    // @unchecked Sendable: guarded by `lock`.
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func secret(for account: String) -> String? { lock.withLock { values[account] } }
    func setSecret(_ value: String?, for account: String) throws { lock.withLock { values[account] = value } }
}

actor RecordingSink: PumpHistorySink {
    var batches: [PumpHistoryBatch] = []
    var fail = false
    var clears = 0
    /// What a read back to a date gave, a list a page.
    var readBack: [[[UInt8]]] = []
    func keepReadBack(_ records: [[UInt8]], pump: UInt32) async throws {
        if fail { throw CocoaError(.fileWriteUnknown) }
        await whileKeeping?()
        readBack.append(records)
    }
    /// Done while a page is being kept.
    var whileKeeping: (@Sendable () async -> Void)?
    func setWhileKeeping(_ work: @escaping @Sendable () async -> Void) { whileKeeping = work }
    var drops = 0
    func dropReadBack() async {
        drops += 1
        readBack = []
    }
    func record(_ batch: PumpHistoryBatch) async throws {
        if fail { throw CocoaError(.fileWriteUnknown) }
        batches.append(batch)
    }
    func setFail(_ value: Bool) { fail = value }
    /// What a store kept from earlier launches holds; `nil` can't tell, as when it can't be read.
    struct Kept: Sendable { var newest: UInt32? }
    private let kept: Kept?
    init(kept: Kept? = nil) { self.kept = kept }
    func newestSequence(of pump: UInt32) async throws -> UInt32? {
        guard let kept else { throw CocoaError(.fileReadUnknown) }
        return kept.newest
    }
    func loadEvents(limit: Int) async -> [HistoryEvent] {
        Array(batches.flatMap(\.events).sorted { $0.date > $1.date }.prefix(limit))
    }
    func clearEvents() async {
        clears += 1
        for i in batches.indices {
            batches[i].events = []
            batches[i].completedBoluses = []
        }
    }
    func completedBoluses() async -> [HistoryBolus] { batches.flatMap(\.completedBoluses) }
}

actor EventLog {
    var events: [PumpEvent] = []
    func append(_ e: PumpEvent) { events.append(e) }
}

/// The pump a suite runs against, under this build's support, which connects to and delivers to both.
enum TestPump: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case tslim, mobi

    var testDescription: String { rawValue }

    var profile: ScriptedPump.Profile {
        switch self {
        case .tslim: return .tslimX2()
        case .mobi: return .mobi()
        }
    }

    var model: faBolusCore.PumpModel {
        switch self {
        case .tslim: return .tslimX2
        case .mobi: return .mobi
        }
    }

    var advertisedName: String {
        switch self {
        case .tslim: return "tslim X2 ***693"
        case .mobi: return "Tandem Mobi 693"
        }
    }

    /// The code the pump pairs with: the t:slim's legacy code, the Mobi's fixed 6-digit one.
    var code: String {
        switch self {
        case .tslim: return ScriptedPump.code
        case .mobi: return ScriptedPump.mobiCode
        }
    }

    /// The secret a Mobi pairing keeps, the scripted Mobi's from the pairing that made it.
    static let mobiSecret = [UInt8](repeating: 0x42, count: 32)

    var pairing: StoredPairing {
        StoredPairing(
            peripheralID: ScriptedPump.peripheralID, model: model, scheme: self == .mobi ? .jpake : .legacy,
            advertisedName: advertisedName, trustedSerial: 1693, pairedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    var credentials: PairingCredentials {
        switch self {
        case .tslim: return .legacy(code: ScriptedPump.code)
        case .mobi: return .jpakeResume(derivedSecret: Self.mobiSecret)
        }
    }

    /// What the session connects to and delivers to: this build's (a t:slim and a Mobi), or a Mobi's test-only
    /// support, the same models.
    var support: PumpSupport {
        switch self {
        case .tslim: return .thisBuild
        case .mobi: return PumpSupport(connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi])
        }
    }

    /// The link's configuration, as the app builds it for the support.
    var linkConfiguration: LinkConfiguration { PumpSession.linkConfiguration(for: support) }

    /// How long a connection takes to hold, and a little more: the link sends untested commands only then.
    var holdSeconds: Double {
        LinkConfiguration().policy(for: self == .mobi ? .mobi : .tslim).holdWindow + 1
    }
}

/// The real session and link over the scripted pump.
@MainActor
final class Rig {
    let clock: ScriptClock
    let pump: ScriptedPump
    let transport: ScriptedTransport
    let connection: PumpConnection
    let ledgerStore: MemoryLedgerStore
    let ledger: DurableBolusLedger
    let store: MemoryPumpSessionStore
    let secrets = MemorySecrets()
    let historySink: any PumpHistorySink
    /// The recording sink, when the rig wasn't given a sink of its own.
    var sink: RecordingSink {
        guard let sink = historySink as? RecordingSink else { preconditionFailure("this rig has its own sink") }
        return sink
    }
    let session: PumpSession
    let model: TestPump
    let log = EventLog()
    private var listener: Task<Void, Never>?

    static let pairing = StoredPairing(
        peripheralID: ScriptedPump.peripheralID, model: .tslimX2, scheme: .legacy, advertisedName: "tslim X2 ***693",
        trustedSerial: 1693, pairedAt: Date(timeIntervalSince1970: 1_700_000_000))

    /// - Parameters:
    ///   - model: the pump: a t:slim unless a suite runs over both.
    ///   - asShipped: the app's own support and link configuration, whatever the pump.
    ///   - paired: start with the scripted pump's pairing stored.
    ///   - ledger: the ledger saved before this launch.
    ///   - support: the session's and the link's support in place of the pump's own (the Debug menu's overrides).
    init(
        model: TestPump = .tslim, asShipped: Bool = false, paired: Bool = true, ledger saved: RemoteBolusLedger? = nil,
        ledgerStore: MemoryLedgerStore? = nil, record: PumpSessionRecord? = nil, sink: (any PumpHistorySink)? = nil,
        configure: (ScriptedPump) -> Void = { _ in },
        configuration: PumpSession.Configuration = PumpSession.Configuration(), support: PumpSupport? = nil
    ) {
        self.model = model
        historySink = sink ?? RecordingSink()
        clock = ScriptClock()
        pump = ScriptedPump(clock: clock, profile: model.profile)
        // A paired Mobi keeps the secret of the pairing the stored one came from.
        if model == .mobi, paired || record?.pairing != nil { pump.jpakeSecret = TestPump.mobiSecret }
        configure(pump)
        transport = ScriptedTransport(pump: pump)
        connection = PumpConnection(
            transport: transport, clock: clock,
            config: asShipped
                ? PumpSession.linkConfiguration(for: .thisBuild)
                : support.map(PumpSession.linkConfiguration(for:)) ?? model.linkConfiguration)
        self.ledgerStore = ledgerStore ?? MemoryLedgerStore(saved)
        let clock = self.clock
        let sessionClock = SessionClock(now: { clock.date }, uptime: { clock.elapsed })
        ledger = DurableBolusLedger(store: self.ledgerStore, now: clock.date, clock: sessionClock)
        store = MemoryPumpSessionStore(record ?? (paired ? PumpSessionRecord(pairing: model.pairing) : nil))
        let pairingSecrets = PairingSecrets(store: secrets)
        if paired { try? pairingSecrets.store(model.credentials) }
        var configuration = configuration
        configuration.support = asShipped ? .thisBuild : support ?? model.support
        session = PumpSession(
            connection: connection, ledger: ledger, store: store, secrets: pairingSecrets, historySink: historySink,
            configuration: configuration, clock: sessionClock)
    }

    /// Bluetooth on, the app in the foreground, the session started: with a stored pairing the link comes
    /// up at once.
    func start(restoring: Bool = false) async {
        let stream = await session.events()
        let log = self.log
        listener = Task { for await e in stream { await log.append(e) } }
        if !restoring { connection.setAppActive(true) }
        transport.start(restoring: restoring)
        await session.start(runTicker: false)
        await settle()
    }

    /// `start`, then 11 s so the connection has held: the link sends untested commands (InitiateBolus
    /// at API 2.5 is one) only after the hold. A read the pump drops the link for at the hold (its unsupported
    /// reads) costs a cooldown and a reconnect, which this waits out.
    func startHeld() async {
        await start()
        await run(for: model.holdSeconds, step: 1)
        await untilConnected()
    }

    /// The pump's pairing code, for `pair`.
    var code: String { model.code }

    /// Moves time on in 0.5 s steps until the link is connected again, for up to `limit` seconds: a drop
    /// waits its cooldown before the link reconnects.
    func untilConnected(limit: Double = 5) async {
        await settle()
        var elapsed = 0.0
        while await session.state.link != .connected, elapsed < limit {
            await run(for: 0.5)
            elapsed += 0.5
        }
    }

    /// Lets the session and the link finish what they're doing: link events handled, the queue drained, or
    /// only the clock left to wait for.
    ///
    /// A request the pump leaves unanswered never lets the session go quiet, so this also returns once nothing
    /// moves: for many turns, and then across `drainExecutor`, which waits for work already handed to the
    /// other threads. It counts turns, not time, so a loaded machine gets there later instead of asserting too
    /// early. The rounds are bounded, the last ones with a little real time, so a session that never stops
    /// moving doesn't hang the suite.
    func settle() async {
        var quietRounds = 0
        var stillRounds = 0
        var drains = 0
        var last: Progress?
        for round in 0..<2200 {
            if round < 2000 { await Task.yield() } else { try? await Task.sleep(nanoseconds: 1_000_000) }
            let progress = await progress()
            if progress.isQuiet {
                quietRounds += 1
                if quietRounds > 20 { return }
            } else {
                quietRounds = 0
            }
            guard progress == last else {
                last = progress
                stillRounds = 0
                drains = 0
                continue
            }
            stillRounds += 1
            if stillRounds >= 40 {
                await Self.drainExecutor()
                drains += 1
                if drains > 3 { return }
                stillRounds = 30
            }
        }
    }

    /// What changes whenever the session, the link or the pump does something: a request queued or taken, a
    /// command to the transport, a timer set.
    private struct Progress: Equatable {
        var session: PumpSession.Activity
        var commands: Int
        var timersSet: Int
        var isQuiet: Bool { session.isQuiet }
    }

    private func progress() async -> Progress {
        let session = await session.activity
        return Progress(session: session, commands: transport.commands.count, timersSet: clock.timersSet)
    }

    /// Returns once every thread of the concurrency pool has taken new work, so work queued before has started.
    private static func drainExecutor() async {
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<ProcessInfo.processInfo.activeProcessorCount {
                group.addTask { await Task.yield() }
            }
        }
    }

    /// Moves time on in steps, ticking the session at each, as the app's timer would.
    func run(for seconds: Double, step: Double = 0.5) async {
        var elapsed = 0.0
        while elapsed < seconds {
            let s = min(step, seconds - elapsed)
            clock.advance(by: s)
            elapsed += s
            await session.tick()
            await settle()
        }
    }

    /// Starts `work` and moves time on, as `run` does, for at least `minimum` seconds and then until `work`
    /// returns, up to `limit` seconds in all. Returns its result, or records an issue and returns nil if it
    /// hadn't returned by then.
    ///
    /// For work that waits on the clock (a deadline, the hold, a poll): how much clock it needs depends on
    /// how many turns the actors get between steps, so a fixed `run` followed by an unbounded wait hangs
    /// the suite on a loaded machine instead of failing. Work that returns within `minimum` sees exactly
    /// the clock a plain `run(for: minimum)` gives it.
    @discardableResult
    func run<T: Sendable>(
        for minimum: Double = 0, upTo limit: Double, step: Double = 0.5,
        sourceLocation: SourceLocation = #_sourceLocation,
        finishing work: @escaping @Sendable () async -> T
    ) async -> T? {
        let result = Finished<T>()
        Task { @MainActor in result.value = await work() }
        var elapsed = 0.0
        while elapsed < minimum || (result.value == nil && elapsed < limit) {
            let s = min(step, max(minimum, limit) - elapsed)
            clock.advance(by: s)
            elapsed += s
            await session.tick()
            await settle()
        }
        if result.value == nil {
            Issue.record(
                "didn't return within \(max(minimum, limit)) s of the pump's clock", sourceLocation: sourceLocation)
        }
        return result.value
    }

    /// `task`'s result once it returns, without moving the clock. Records an issue and returns nil if it
    /// hasn't within `seconds` of real time (generous, for a loaded machine): a test whose work waits on a clock that nothing moves fails
    /// where it waited, instead of hanging the suite.
    @discardableResult
    func value<T: Sendable>(
        of task: Task<T, Never>, within seconds: Double = 120, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> T? {
        let result = Finished<T>()
        Task { @MainActor in result.value = await task.value }
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while result.value == nil, ContinuousClock.now < deadline {
            await settle()
            if result.value == nil { try? await Task.sleep(nanoseconds: 1_000_000) }
        }
        if result.value == nil {
            Issue.record(
                "didn't return within \(seconds) s with the pump's clock stopped", sourceLocation: sourceLocation)
        }
        return result.value
    }

    /// `value(of:)` for a task that can throw: nil if it threw, or hadn't returned in time.
    @discardableResult
    func value<T: Sendable>(
        of task: Task<T, any Error>, within seconds: Double = 120, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> T? {
        let plain = Task { try? await task.value }
        return await value(of: plain, within: seconds, sourceLocation: sourceLocation) ?? nil
    }

    /// Waits for `condition`, settling between checks.
    func until(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            await settle()
        }
        return await condition()
    }

    var events: [PumpEvent] { get async { await log.events } }

    func outcomes(_ key: RemoteBolusLedger.Key) async -> [BolusOutcome] {
        await events.compactMap {
            if case .bolusOutcome(let k, let o) = $0, k == key { return o }
            return nil
        }
    }

    func stop() async {
        await session.stop()
        listener?.cancel()
    }
}

extension PumpSession {
    /// Counts a dose as being prepared, or not any more, as `prepareDose` does while it reads its inputs.
    func setPreparingDose(_ count: Int) { preparingDose = count }

    /// Nothing can happen until time moves: nothing in flight, and nothing queued that may be sent (an
    /// untested command waits for the hold; a history page waits for its frames or its quiet timeout).
    var isQuiet: Bool { !sending && nextJobIndex() == nil }

    /// `isQuiet`, with what moves as requests are queued, sent and answered.
    struct Activity: Equatable, Sendable {
        var isQuiet: Bool
        var isSending: Bool
        var queued: Int
        var lastJobID: UInt64
    }

    var activity: Activity {
        Activity(isQuiet: isQuiet, isSending: sending, queued: queue.count, lastJobID: nextJobID)
    }
}

/// A dose as the composer would produce it.
func composed(
    _ units: Double, id: String = "phone-1", origin: DoseRequest.Origin = .phone, carbs: Double? = nil,
    bg: Int? = nil, iob: Double? = nil, carbUnits: Double? = nil
) -> ComposedDose {
    ComposedDose(
        request: DoseRequest(id: id, origin: origin, shape: .now(units: units), carbsGrams: carbs, bgMgdl: bg),
        calculatorIOBUnits: iob, correctionGlucoseMgdl: bg, calculatorCarbUnits: carbUnits,
        usedIncludedStaleGlucose: false, notices: [])
}

extension RemoteDoseDecision {
    var dose: ComposedDose? {
        if case .deliver(let dose) = self { return dose }
        return nil
    }
    var refusal: DoseRefusal? {
        if case .refused(let refusal) = self { return refusal }
        return nil
    }
}

/// What a `Rig.run(upTo:finishing:)` task returned, once it has.
@MainActor
private final class Finished<T> {
    var value: T?
}
