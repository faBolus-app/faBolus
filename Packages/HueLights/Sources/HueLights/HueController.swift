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
        /// What that look showed.
        public var source: HueLookSource?
        /// When the bridge confirmed it.
        public var confirmedAt: Date?
    }

    /// By `HueTarget.id`.
    public var held: [String: Held] = [:]
    /// What each light showed before faBolus first took it, by light id.
    public var saved: [String: HueLightSnapshot] = [:]
    /// Targets someone switched off while faBolus was lighting them, by `HueTarget.id`, with what the look
    /// they switched off showed. faBolus let go of them without putting them back, and leaves them off
    /// until something more urgent shows, nothing shows, or, for the glucose color, someone switches one on.
    public var dismissed: [String: HueLookSource] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case held, saved, dismissed }

    // A field a later build adds falls back to empty, so a state saved by an earlier build still decodes and
    // the lights it holds are still put back.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        held = try c.decodeIfPresent([String: Held].self, forKey: .held) ?? [:]
        saved = try c.decodeIfPresent([String: HueLightSnapshot].self, forKey: .saved) ?? [:]
        dismissed = ((try? c.decodeIfPresent([String: HueLookSource].self, forKey: .dismissed)) ?? nil) ?? [:]
    }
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
    /// Wanted targets not taken at the last bridge read, tried again at the next one.
    private var unheld: [String: Unheld] = [:]
    private var lastRead: Date?

    private enum Unheld {
        /// Gone from the bridge; the name is reported.
        case gone(String)
        /// Left alone at night because a light in it was on.
        case on
    }

    // Philips' guidance as quoted by integrators (the developer pages need a login): about ten light
    // commands a second and one grouped-light command a second, shared by every app on the bridge. faBolus
    // stays under both.
    static let groupSpacing: Double = 1.0
    static let lightSpacing: Double = 0.15
    static let retryDelays: [Double] = [30, 60, 120, 300]
    /// How often the bridge is read just to see whether someone switched a light faBolus lit off, or a
    /// light it is leaving alone on. The phone's status changes far more often than that.
    static let readSpacing: Double = 60
    /// How long after a look is confirmed its lights reading off still counts as nobody's doing: a bridge may
    /// report a grouped command's lights a moment late.
    static let settleTime: Double = 10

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
            unheld = [:]
            lastRead = nil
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
        let decision = conditions.map { HueLook.decision(settings, $0) } ?? .release
        let look = decision.look
        status.look = look
        status.night = night
        publish()
        // Until the phone's first status the look isn't known, and letting go would put back, and forget,
        // what faBolus holds only to take it again a moment later. Turning faBolus off needs no status.
        guard conditions != nil || !settings.enabled else { return }
        guard let client else { return }
        if let retryAt, now < retryAt, look == failedLook { return }
        let wanted = look == .release ? [] : settings.targets
        let wantedIDs = Set(wanted.map(\.id))
        unheld = unheld.filter { wantedIDs.contains($0.key) }
        // With nothing showing, or the target no longer chosen, a switched-off light has nothing to wait out.
        let over = state.dismissed.keys.filter { !wantedIDs.contains($0) }
        if !over.isEmpty {
            for id in over { state.dismissed[id] = nil }
            store.saveState(state)
        }
        if let source = decision.source { followDismissals(to: source, inventory: nil) }
        do throws(HueFailure) {
            // Let go of what is no longer wanted first, so a light moving between targets is put back only
            // when nothing still holds it.
            for (id, held) in state.held.sorted(by: { $0.key < $1.key }) where !wantedIDs.contains(id) {
                // At night a light let go of because nothing shows goes off rather than back on: it may have
                // been taken before bedtime, on. One the user turned faBolus off for, or unchose, goes back.
                let off = night && settings.enabled && settings.targets.contains { $0.id == id }
                try await release(id, held, keeping: wantedIDs, off: off, client: client)
            }
            let missing = wanted.filter { state.held[$0.id] == nil && state.dismissed[$0.id] == nil }
            let lit = wanted.compactMap { state.held[$0.id]?.look }.filter(\.isLit)
            // The bridge is read before a lit light is sent a new look, so one someone switched off isn't lit
            // again by a calmer alert; and at most once a `readSpacing` otherwise.
            let readDue = lastRead.map { now.timeIntervalSince($0) >= Self.readSpacing } ?? true
            let mustRead = missing.contains { unheld[$0.id] == nil } || lit.contains { $0 != look }
            let watching = !lit.isEmpty || !state.dismissed.isEmpty || !missing.isEmpty
            if mustRead || (readDue && watching) {
                let inventory = try await client.inventory()
                lastRead = clock()
                noticeSwitchedOff(wanted, inventory: inventory, showing: decision.source)
                if let source = decision.source { followDismissals(to: source, inventory: inventory) }
                for target in wanted where state.held[target.id] == nil && state.dismissed[target.id] == nil {
                    guard let (lights, resource) = inventory.resolve(target) else {
                        unheld[target.id] = .gone(target.name)
                        continue
                    }
                    // At night only lights that are off are taken. One that's on was left on by someone
                    // awake, and putting it back later would light a room they may have fallen asleep in.
                    if night, lights.contains(where: { inventory.light($0)?.snapshot.on == true }) {
                        unheld[target.id] = .on
                        continue
                    }
                    unheld[target.id] = nil
                    take(target, lights: lights, resource: resource, from: inventory)
                }
                store.saveState(state)
            }
            // A target gone from the bridge is reported, but the others are still driven.
            var gone: [String] = wanted.compactMap {
                if case .gone(let name) = unheld[$0.id] { name } else { nil }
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
                held.source = decision.source
                held.confirmedAt = clock()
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

    /// A target faBolus lit whose lights are all off now was switched off by someone who saw it. faBolus
    /// lets go of it without putting it back, and remembers what it showed.
    private func noticeSwitchedOff(_ wanted: [HueTarget], inventory: HueInventory, showing: HueLookSource?) {
        let now = clock()
        for target in wanted {
            guard let held = state.held[target.id], held.look?.isLit == true,
                let source = held.source ?? showing
            else { continue }
            if let confirmedAt = held.confirmedAt, now.timeIntervalSince(confirmedAt) < Self.settleTime { continue }
            // A light the bridge no longer lists says nothing either way.
            let on = held.lights.compactMap { inventory.light($0)?.snapshot.on }
            guard !on.isEmpty, !on.contains(true) else { continue }
            state.held[target.id] = nil
            let covered = Set(state.held.values.flatMap(\.lights))
            state.saved = state.saved.filter { covered.contains($0.key) }
            state.dismissed[target.id] = source
            store.saveState(state)
        }
    }

    /// Moves each switched-off target along with what shows now. Something more urgent than what was
    /// switched off lights it again. Something calmer becomes what it waits out, so a later rise lights it.
    /// And under the glucose color, a light someone switched back on is colored again.
    private func followDismissals(to showing: HueLookSource, inventory: HueInventory?) {
        var changed = false
        for (id, seen) in state.dismissed {
            if showing.isMoreUrgent(than: seen) {
                state.dismissed[id] = nil
                changed = true
                continue
            }
            if seen != showing {
                state.dismissed[id] = showing
                changed = true
            }
            if showing == .glucose, let inventory, let target = settings.targets.first(where: { $0.id == id }),
                let (lights, _) = inventory.resolve(target),
                lights.contains(where: { inventory.light($0)?.snapshot.on == true })
            {
                state.dismissed[id] = nil
                changed = true
            }
        }
        if changed { store.saveState(state) }
    }

    /// When the current run of failures began.
    private func failureSince() -> Date {
        if case .failed(_, let first) = status.link { return first }
        return clock()
    }

    private func take(_ target: HueTarget, lights: [String], resource: HueResourceRef, from inventory: HueInventory) {
        for id in lights where state.saved[id] == nil {
            if let snapshot = inventory.light(id)?.snapshot { state.saved[id] = snapshot }
        }
        state.held[target.id] = HueControllerState.Held(
            target: target, lights: lights, resource: resource,
            light: resource.kind == .light ? inventory.light(resource.id) : nil, look: nil)
    }

    private func release(
        _ id: String, _ held: HueControllerState.Held, keeping: Set<String>, off: Bool, client: any HueBridgeAPI
    ) async throws(HueFailure) {
        let stillHeld = Set(state.held.filter { keeping.contains($0.key) }.values.flatMap(\.lights))
        for light in held.lights where !stillHeld.contains(light) {
            // Another held target being released may have restored it already in this pass.
            guard let snapshot = state.saved[light] else { continue }
            do throws(HueFailure) {
                let command = off ? HueCommand(on: false) : snapshot.restoreCommand
                try await send(command, to: HueResourceRef(kind: .light, id: light), client: client)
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
