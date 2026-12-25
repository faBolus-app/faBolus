import Foundation
import faBolusCore

/// The result of the CGM test from settings. Determinate: the coordinator re-evaluates on a timer
/// rather than spinning. A reading already held always wins, even past the timeout, so a late tick
/// never downgrades a real result. A source that reports a problem (or needs setup) ends the test at
/// once with that reason; there is nothing to wait for.
public enum CgmTestOutcome: Equatable, Sendable {
    case waiting
    case success(GlucoseSample)
    case timeout(detail: String?)

    public static func testOutcome(
        latest: GlucoseSample?, status: GlucoseSourceStatus, elapsed: TimeInterval, timeout: TimeInterval
    ) -> CgmTestOutcome {
        if let latest { return .success(latest) }
        switch status {
        case .unavailable(let problem): return .timeout(detail: problem.message)
        case .needsSetup: return .timeout(detail: "Not set up yet.")
        default: break
        }
        if elapsed >= timeout { return .timeout(detail: nil) }
        return .waiting
    }
}

/// Runs the CGM test against the source already running, never a second instance: a second
/// Bluetooth central would need a second restore identifier, and a reading the running source
/// already has should show at once. Depends only on injected closures, so its states are tested
/// without a source or a clock.
@MainActor
public final class CgmTestCoordinator {
    /// What the test watches: the running source's id, kind and state.
    public struct Probe: Sendable {
        public let id: String
        public let connectionKind: GlucoseConnectionKind
        public let state: GlucoseSourceState

        public init(id: String, connectionKind: GlucoseConnectionKind, state: GlucoseSourceState) {
            self.id = id
            self.connectionKind = connectionKind
            self.state = state
        }

        /// A snapshot of `source`.
        public static func of(_ source: any GlucoseSource) async -> Probe {
            Probe(id: source.id, connectionKind: source.connectionKind, state: await source.state)
        }
    }

    public struct State: Equatable, Sendable {
        public var inProgress = false
        public var elapsedSeconds = 0
        public var timeoutSeconds = 0
        public var outcome: CgmTestOutcome?
    }

    /// Why there is no running source to test.
    public enum NothingRunning: Sendable {
        case noneSelected
        /// Held off after repeated unclean starts.
        case paused
        /// Chosen, but not running.
        case stopped

        var message: String {
            switch self {
            case .noneSelected: return "No backup source is selected."
            case .paused:
                return "The backup source is paused after repeated restarts. It starts again on its own. "
                    + "To start it now, choose None, then choose it again."
            case .stopped: return "The backup source isn't running."
            }
        }
    }

    /// The running source, or `nil` when none runs.
    public var probe: @MainActor () async -> Probe? = { nil }
    /// Asked when `probe` finds no running source.
    public var nothingRunning: @MainActor () -> NothingRunning = { .noneSelected }
    public var now: @MainActor () -> Date = { Date() }
    public var scheduleTick: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(1)) }
    public var onStateChanged: @MainActor (State) -> Void = { _ in }

    public private(set) var state = State() {
        didSet { if state != oldValue { onStateChanged(state) } }
    }
    private var pollTask: Task<Void, Never>?

    public init() {}

    /// How long the test waits: one Dexcom wake cycle and a margin for Bluetooth, a sign-in and a
    /// round trip for the cloud.
    public static func timeout(for kind: GlucoseConnectionKind) -> TimeInterval {
        switch kind {
        case .localBLE: return 6 * 60
        case .cloudPoll: return 20
        }
    }

    /// The test stops when the running source is no longer the one it started against.
    public static func shouldAbort(startedSourceID: String, currentProbeID: String?) -> Bool {
        currentProbeID != startedSourceID
    }

    /// One step of the test. Returns `true` when the run ended (success, timeout or abort).
    @discardableResult
    public func performTick(startedSourceID: String, startedAt: Date, timeout: TimeInterval) async -> Bool {
        let current = await probe()
        // A run replaced by a newer `start` while it waited leaves the new run's state alone.
        guard !Task.isCancelled else { return true }
        guard let probe = current, !Self.shouldAbort(startedSourceID: startedSourceID, currentProbeID: probe.id)
        else {
            // Source changed or cleared: leave no frozen "waiting" behind.
            state.inProgress = false
            state.outcome = nil
            return true
        }
        let elapsed = now().timeIntervalSince(startedAt)
        state.elapsedSeconds = Int(elapsed)
        let outcome = CgmTestOutcome.testOutcome(
            latest: probe.state.latest, status: probe.state.status, elapsed: elapsed, timeout: timeout)
        state.outcome = outcome
        if case .waiting = outcome { return false }
        state.inProgress = false
        return true
    }

    /// Starts (or restarts) the test. With no source running it ends at once and says why.
    public func start() async {
        pollTask?.cancel()
        guard let probe = await probe() else {
            state = State(outcome: .timeout(detail: nothingRunning().message))
            return
        }
        let timeout = Self.timeout(for: probe.connectionKind)
        state = State(inProgress: true, elapsedSeconds: 0, timeoutSeconds: Int(timeout), outcome: nil)
        let startedAt = now()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await self.performTick(startedSourceID: probe.id, startedAt: startedAt, timeout: timeout) { return }
                await self.scheduleTick()
            }
        }
    }

    /// Waits for the running test to end. For tests.
    func waitForPollTask() async {
        await pollTask?.value
    }
}
