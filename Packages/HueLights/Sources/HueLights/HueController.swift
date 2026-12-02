import Foundation
import faBolusCore

/// What the controller has taken and must give back: saved across launches, so lights faBolus colored
/// before a crash or relaunch are still restored when it lets go.
public struct HueControllerState: Sendable, Hashable, Codable {
    public struct Held: Sendable, Hashable, Codable {
        public var target: HueTarget
        public var lights: [String]
        public var resource: HueResourceRef
        /// What a single light can show, so it isn't sent a color it can't take; `nil` for a room or zone,
        /// whose grouped light passes each bulb what it can show.
        public var light: HueLightInfo?
        /// The look last confirmed by the bridge; `nil` until a command for it succeeds.
        public var look: HueLook?
    }

    /// By `HueTarget.id`.
    public var held: [String: Held] = [:]
    /// What each light showed before faBolus first took it, by light id.
    public var saved: [String: HueLightSnapshot] = [:]

    public init() {}
}

/// Where the controller's state is kept.
public protocol HueStatePersisting: Sendable {
    func loadState() -> HueControllerState?
    func saveState(_ state: HueControllerState)
}

/// How the lights are doing, for the settings screen.
public struct HueStatus: Sendable, Hashable {
    public enum Link: Sendable, Hashable {
        case notPaired
        /// Paired, nothing sent yet.
        case idle
        case ok(at: Date)
        case failed(HueFailure, since: Date)
    }

    public var link: Link
    public var look: HueLook
    public var night: Bool

    public init(link: Link, look: HueLook, night: Bool) {
        self.link = link
        self.look = look
        self.night = night
    }
}

/// Drives the chosen lights to the look the settings and conditions call for.
///
/// It runs on its own and is only ever told things: the app hands it new conditions without waiting, and
/// a bridge that is slow or gone delays nothing but the lights. Commands go out only when the look
/// changes, paced under the bridge's limits, and a failed one is tried again after a growing wait.
public actor HueController {
    public typealias ClientFactory = @Sendable (HueBridgeConfig, String) -> any HueBridgeAPI

    private let store: any HueStatePersisting
    private let makeClient: ClientFactory
    private let clock: @Sendable () -> Date
    private let wait: @Sendable (Double) async -> Void

    private var settings = HueSettings()
    private var conditions: HueConditions?
    private var client: (any HueBridgeAPI)?
    private var state: HueControllerState
    private var status: HueStatus
    private var statusContinuations: [UUID: AsyncStream<HueStatus>.Continuation] = [:]

    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var running = false
    private var dirty = false
    private var failures = 0
    private var retryAt: Date?
    /// The look that failed: the wait before trying again holds only while the same look is wanted, so a new
    /// alert is tried at once.
    private var failedLook: HueLook?
    private var lastGroupCommand: Date?
    private var lastLightCommand: Date?

    // Philips' guidance as quoted by integrators (the developer pages need a login): about ten light
    // commands a second and one grouped-light command a second, shared by every app on the bridge. faBolus
    // stays under both.
    static let groupSpacing: Double = 1.0
    static let lightSpacing: Double = 0.15
    static let retryDelays: [Double] = [30, 60, 120, 300]

    public init(
        store: any HueStatePersisting, makeClient: @escaping ClientFactory = { HueHTTPClient(bridge: $0, key: $1) },
        clock: @escaping @Sendable () -> Date = { Date() },
        wait: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.store = store
        self.makeClient = makeClient
        self.clock = clock
        self.wait = wait
        state = store.loadState() ?? HueControllerState()
        status = HueStatus(link: .notPaired, look: .release, night: false)
    }

    // MARK: Inputs

    public func setBridge(_ bridge: HueBridgeConfig?, key: String?) {
        if let bridge, let key {
            client = makeClient(bridge, key)
            failures = 0
            retryAt = nil
            setLink(.idle)
        } else {
            client = nil
            // A bridge that's gone can't be asked to restore anything: what was held is dropped with it.
            state = HueControllerState()
            store.saveState(state)
            setLink(.notPaired)
        }
        kick()
    }

    public func setSettings(_ settings: HueSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        // A change the user just made is tried at once, not after a failure's wait.
        retryAt = nil
        kick()
    }

    public func setConditions(_ conditions: HueConditions) {
        self.conditions = conditions
        kick()
    }

    /// Puts every held light back and waits for it, before the bridge is forgotten. False when the bridge
    /// couldn't be reached for all of them.
    public func releaseAll() async -> Bool {
        var off = settings
        off.enabled = false
        settings = off
        retryAt = nil
        kick()
        await settled()
        return state.held.isEmpty
    }

    public func statuses() -> AsyncStream<HueStatus> {
        let (stream, continuation) = AsyncStream<HueStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        statusContinuations[id] = continuation
        continuation.yield(status)
        continuation.onTermination = { [weak self] _ in Task { await self?.removeStatus(id) } }
        return stream
    }

    public var currentStatus: HueStatus { status }
    public var heldState: HueControllerState { state }

    private func removeStatus(_ id: UUID) { statusContinuations[id] = nil }

    /// Returns once no reconcile pass is running or queued.
    public func settled() async {
        while running || dirty {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    // MARK: Reconciling

    /// Runs reconcile passes until nothing new arrived during one. Never more than one at a time.
    private func kick() {
        dirty = true
        guard !running else { return }
        running = true
        Task { await self.drain() }
    }

    private func drain() async {
        while dirty {
            dirty = false
            await reconcile()
        }
        running = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func reconcile() async {
        let now = clock()
        let night = settings.isNight(focusAsksForNight: conditions?.focusAsksForNight ?? false)
        let look = conditions.map { HueLook.decide(settings, $0) } ?? .release
        status.look = look
        status.night = night
        publish()
        guard let client else { return }
        if let retryAt, now < retryAt, look == failedLook { return }
        let wanted = look == .release ? [] : settings.targets
        let wantedIDs = Set(wanted.map(\.id))
        do throws(HueFailure) {
            // Let go of what is no longer wanted first, so a light moving between targets is put back only
            // when nothing still holds it.
            for (id, held) in state.held.sorted(by: { $0.key < $1.key }) where !wantedIDs.contains(id) {
                try await release(id, held, keeping: wantedIDs, client: client)
            }
            // A target gone from the bridge is reported, but the others are still driven.
            var gone: [String] = []
            let missing = wanted.filter { state.held[$0.id] == nil }
            if !missing.isEmpty {
                let inventory = try await client.inventory()
                for target in missing {
                    do throws(HueFailure) {
                        try take(target, from: inventory)
                    } catch .targetMissing(let name) {
                        gone.append(name)
                    }
                }
                store.saveState(state)
            }
            for target in wanted {
                guard var held = state.held[target.id], held.look != look else { continue }
                guard let command = HueCommand.forLook(look, light: held.light) else { continue }
                do throws(HueFailure) {
                    try await send(command, to: held.resource, client: client)
                } catch .targetMissing {
                    gone.append(target.name)
                    continue
                }
                held.look = look
                state.held[target.id] = held
                store.saveState(state)
            }
            failures = 0
            retryAt = nil
            failedLook = nil
            if let name = gone.first {
                setLink(.failed(.targetMissing(name), since: failureSince()))
            } else if !wanted.isEmpty || status.link != .idle {
                setLink(.ok(at: clock()))
            }
        } catch {
            // The look of a target whose command failed stays unconfirmed, so the next pass sends it again.
            let delay = Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
            failures += 1
            retryAt = clock().addingTimeInterval(delay)
            failedLook = look
            setLink(.failed(error, since: failureSince()))
        }
    }

    /// When the current run of failures began.
    private func failureSince() -> Date {
        if case .failed(_, let first) = status.link { return first }
        return clock()
    }

    private func take(_ target: HueTarget, from inventory: HueInventory) throws(HueFailure) {
        guard let (lights, resource) = inventory.resolve(target) else { throw .targetMissing(target.name) }
        for id in lights where state.saved[id] == nil {
            if let snapshot = inventory.light(id)?.snapshot { state.saved[id] = snapshot }
        }
        state.held[target.id] = HueControllerState.Held(
            target: target, lights: lights, resource: resource,
            light: resource.kind == .light ? inventory.light(resource.id) : nil, look: nil)
    }

    private func release(
        _ id: String, _ held: HueControllerState.Held, keeping: Set<String>, client: any HueBridgeAPI
    ) async throws(HueFailure) {
        let stillHeld = Set(state.held.filter { keeping.contains($0.key) }.values.flatMap(\.lights))
        for light in held.lights where !stillHeld.contains(light) {
            // Another held target being released may have restored it already in this pass.
            guard let snapshot = state.saved[light] else { continue }
            do throws(HueFailure) {
                try await send(snapshot.restoreCommand, to: HueResourceRef(kind: .light, id: light), client: client)
            } catch .targetMissing {
                // A light removed from the bridge has nothing to restore, and must not hold up the others.
            }
            state.saved[light] = nil
            store.saveState(state)
        }
        state.held[id] = nil
        // A light no held target covers any more has nothing left to restore.
        let covered = Set(state.held.values.flatMap(\.lights))
        state.saved = state.saved.filter { covered.contains($0.key) }
        store.saveState(state)
    }

    private func send(_ command: HueCommand, to resource: HueResourceRef, client: any HueBridgeAPI)
        async throws(HueFailure)
    {
        let spacing = resource.kind == .groupedLight ? Self.groupSpacing : Self.lightSpacing
        let last = resource.kind == .groupedLight ? lastGroupCommand : lastLightCommand
        if let last {
            let gap = spacing - clock().timeIntervalSince(last)
            if gap > 0 { await wait(gap) }
        }
        defer {
            if resource.kind == .groupedLight { lastGroupCommand = clock() } else { lastLightCommand = clock() }
        }
        try await client.send(command, to: resource)
    }

    private func setLink(_ link: HueStatus.Link) {
        status.link = link
        publish()
    }

    private func publish() {
        for continuation in statusContinuations.values { continuation.yield(status) }
    }
}
