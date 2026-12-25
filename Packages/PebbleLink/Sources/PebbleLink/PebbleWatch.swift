import Foundation

/// Where the chosen watch and its key are kept.
@MainActor
public protocol PebbleWatchStore: AnyObject {
    var watchID: UUID? { get set }
    var key: Data? { get }
    /// False when it couldn't be saved. nil deletes it.
    func saveKey(_ key: Data?) -> Bool
}

/// Milliseconds that never go back and count while the phone sleeps, and a timer on them.
@MainActor
public protocol PebbleWatchClock: AnyObject {
    var now: UInt64 { get }
    /// Runs `action` at `time`, in place of what was set before; nil only drops that.
    func set(_ time: UInt64?, _ action: @escaping @MainActor () -> Void)
}

@MainActor
public final class SystemPebbleWatchClock: PebbleWatchClock {
    private var timer: Task<Void, Never>?
    public init() {}
    public var now: UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000 }
    public func set(_ time: UInt64?, _ action: @escaping @MainActor () -> Void) {
        timer?.cancel()
        timer = time.map { time in
            let wait = time > now ? time - now : 0
            return Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int64(clamping: wait)), clock: .continuous)
                if !Task.isCancelled { action() }
            }
        }
    }
}

/// faBolus's end of the link to a Pebble: the chosen watch, its key, and messages both ways.
@MainActor
public final class PebbleWatch {
    /// The first thing that stands in the way of a message, or `.ready`.
    public enum Status: Sendable, Hashable {
        case noWatch
        case bluetoothOff
        /// faBolus may not use Bluetooth.
        case bluetoothNotAllowed
        case away
        /// The watch doesn't run faBolus's firmware.
        case noFaBolus
        /// The watch and faBolus have to pair (again).
        case notPaired
        /// The watch's faBolus is of another version.
        case otherVersion
        case connecting
        case ready
    }

    public enum Event: Sendable, Hashable {
        case status(Status)
        /// A message from the watch, each at most once in a session.
        case message(Data)
        /// The watch has the message sent last.
        case sent
        /// The message sent last wasn't confirmed. The watch may have it all the same.
        case notConfirmed
        case paired
        case pairFailed(LinkCore.PairFailure)
    }

    public private(set) var status: Status = .noWatch

    private let radio: any WatchRadio
    private let store: any PebbleWatchStore
    private let clock: any PebbleWatchClock
    private let core = LinkCore(role: .phone)
    private var handler: (@MainActor (Event) -> Void)?
    private var power = WatchRadioEvent.Power.unknown
    private var isConnected = false
    private var hasService = true
    private var refusal: Status?
    private var waiting: [LinkCore.Event] = []
    private var isPassingOn = false

    public init(radio: any WatchRadio, store: any PebbleWatchStore, clock: any PebbleWatchClock) {
        self.radio = radio
        self.store = store
        self.clock = clock
        core.send = { [weak self] frame in
            MainActor.assumeIsolated { self?.radio.send(frame) ?? true }
        }
        core.saveKey = { [weak self] key in
            MainActor.assumeIsolated { self?.store.saveKey(key) ?? false }
        }
    }

    public func start(_ handler: @escaping @MainActor (Event) -> Void) {
        guard self.handler == nil else { return }
        self.handler = handler
        core.setKey(store.watchID == nil ? nil : store.key, now: clock.now)
        // Before the radio starts, so it knows the watch when iOS hands the connection back.
        radio.use(store.watchID)
        radio.start { [weak self] in self?.heard($0) }
        settle()
    }

    public func watchesToChooseFrom() -> [FoundWatch] { radio.watches() }

    /// Uses this watch from now on. Another one needs its own pairing. False when the old key can't be deleted.
    @discardableResult
    public func choose(_ id: UUID?) -> Bool {
        guard id != store.watchID else { return true }
        // First, so the old key never belongs to the new watch.
        guard store.saveKey(nil) else { return false }
        core.setKey(nil, now: clock.now)
        store.watchID = id
        refusal = nil
        hasService = true
        radio.use(id)
        settle()
        return true
    }

    /// Pairs with the code the watch shows. `.paired` or `.pairFailed` follows.
    public func pair(code: String) throws(LinkCore.LinkError) {
        defer { settle() }
        try core.pair(code: code, now: clock.now)
    }

    public func cancelPairing() {
        core.cancelPairing(now: clock.now)
        settle()
    }

    /// Sends one message; `.sent` or `.notConfirmed` follows before the next one can go.
    public func send(_ message: Data) throws(LinkCore.LinkError) {
        defer { settle() }
        try core.send(message, now: clock.now)
    }

    private func heard(_ event: WatchRadioEvent) {
        let now = clock.now
        switch event {
        case .power(let p):
            power = p
        case .connected(let maxFrame):
            isConnected = true
            hasService = true
            refusal = nil
            core.connected(maxFrame: maxFrame, now: now)
        case .disconnected:
            isConnected = false
            core.disconnected(now: now)
        case .noService:
            hasService = false
        case .received(let frame): core.receive(frame, now: now)
        case .ready: core.ready(now: now)
        }
        settle()
    }

    /// Passes on what happened, then sets the timer. A handler may call back in: what it causes comes after.
    private func settle() {
        waiting += core.takeEvents()
        guard !isPassingOn else { return }
        isPassingOn = true
        repeat {
            while !waiting.isEmpty { passOn(waiting.removeFirst()) }
            let new = currentStatus()
            if new != status {
                status = new
                handler?(.status(new))
            }
        } while !waiting.isEmpty || currentStatus() != status
        isPassingOn = false
        clock.set(core.deadline) { [weak self] in
            guard let self else { return }
            self.core.tick(now: self.clock.now)
            self.settle()
        }
    }

    private func passOn(_ event: LinkCore.Event) {
        switch event {
        case .sessionUp: refusal = nil
        case .sessionDown: break
        case .watchNotPaired: refusal = .notPaired
        case .watchOtherVersion: refusal = .otherVersion
        case .message(let message): handler?(.message(message))
        case .sent: handler?(.sent)
        case .notConfirmed: handler?(.notConfirmed)
        case .paired:
            refusal = nil
            handler?(.paired)
        case .pairFailed(let why): handler?(.pairFailed(why))
        }
    }

    private func currentStatus() -> Status {
        if store.watchID == nil { return .noWatch }
        switch power {
        case .off: return .bluetoothOff
        case .notAllowed: return .bluetoothNotAllowed
        case .on, .unknown: break
        }
        if !hasService { return .noFaBolus }
        if !isConnected { return .away }
        if core.isUp { return .ready }
        if !core.hasKey { return .notPaired }
        return refusal ?? .connecting
    }
}
