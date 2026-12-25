import AppleWatchTransport
import Connectivity
import Foundation
import PhoneConnection
import PumpScript
import RemoteProtocol
import TandemMessages
import Testing
import WatchLink
import faBolusCore

@testable import PhoneApp
@testable import RemoteClient
@testable import WatchContent

/// WatchConnectivity between one iPhone and one Apple Watch, as a test needs it: the watch app can close, the wrist can
/// drop, the iPhone can go out of range, and messages can be lost, doubled, held back and let go in another order.
@MainActor
final class PairedDevices {
    enum Fault { case none, lose, loseAnswer, double, hold }

    let phone = End()
    let watch = End()
    /// What happens to each live message, by kind and how many of that kind went before.
    var toPhone: (RemoteMessage.Kind, Int) -> Fault = { _, _ in .none }
    var toWatch: (RemoteMessage.Kind, Int) -> Fault = { _, _ in .none }

    private(set) var watchAppOpen = false
    private(set) var inRange = true
    private var counts: [String: Int] = [:]
    private var held: [() -> Void] = []
    /// Left for the watch app, which finds only the newest.
    private var waiting: KeptMessages?
    private(set) var keptCount = 0
    private(set) var faceUpdates: [KeptMessages] = []
    /// Live messages handed over while the other side couldn't take one: WatchConnectivity refuses those at once.
    private(set) var refused = 0

    /// One end, as its app sees it.
    @MainActor
    final class End: ConnectivitySession {
        fileprivate(set) var state = ConnectivityState()
        fileprivate var handler: (@MainActor (ConnectivityEvent) -> Void)?
        fileprivate var onSend: (Data, @escaping @MainActor (Bool) -> Void) -> Void = { _, _ in }
        fileprivate var onKeep: (KeptMessages) -> Void = { _ in }
        fileprivate var onFace: (KeptMessages) -> Void = { _ in }
        fileprivate var onStart: () -> Void = {}

        func start(_ handler: @escaping @MainActor (ConnectivityEvent) -> Void) {
            self.handler = handler
            onStart()
        }
        func send(_ message: Data, completion: @escaping @MainActor (Bool) -> Void) { onSend(message, completion) }
        func send(_ login: GlucoseLogin, completion: @escaping @MainActor (Bool) -> Void) { completion(false) }
        func keep(_ messages: KeptMessages) { onKeep(messages) }
        func updateComplication(_ messages: KeptMessages) { onFace(messages) }
        fileprivate func tell(_ event: ConnectivityEvent) { handler?(event) }
    }

    init() {
        phone.onSend = { [weak self] in self?.carry($0, "<", $1) }
        watch.onSend = { [weak self] in self?.carry($0, ">", $1) }
        phone.onKeep = { [weak self] messages in
            self?.keptCount += 1
            self?.waiting = messages
        }
        phone.onFace = { [weak self] in self?.faceUpdates.append($0) }
        phone.onStart = { [weak self] in self?.update() }
        watch.onStart = { [weak self] in self?.update() }
    }

    /// The states as they are now, told to whichever side's changed. A suspended watch app is told nothing.
    private func update() {
        var now = ConnectivityState()
        now.activated = true
        now.paired = true
        now.installed = true
        now.reachable = inRange
        if watchAppOpen, watch.state != now {
            watch.state = now
            watch.tell(.stateChanged)
        }
        now.reachable = inRange && watchAppOpen
        now.complicationShown = phone.state.complicationShown
        now.complicationUpdatesLeft = phone.state.complicationUpdatesLeft
        if phone.state != now {
            phone.state = now
            phone.tell(.stateChanged)
        }
    }

    func showComplication(updatesLeft: Int) {
        phone.state.complicationShown = true
        phone.state.complicationUpdatesLeft = updatesLeft
    }

    /// The watch app comes to the front, or the wrist drops and watchOS suspends it.
    func openWatchApp() {
        watchAppOpen = true
        update()
        if let waiting {
            self.waiting = nil
            watch.tell(.kept(waiting))
        }
    }

    func closeWatchApp() {
        watchAppOpen = false
        update()
    }

    func move(inRange: Bool) {
        self.inRange = inRange
        update()
    }

    /// Lets the held messages go, the last first when `reversed`.
    func release(reversed: Bool = false) {
        let all = reversed ? held.reversed() : held
        held = []
        for deliver in all { deliver() }
    }

    func sent(_ kind: RemoteMessage.Kind) -> Int { counts[">" + kind.rawValue, default: 0] }

    private func carry(_ data: Data, _ side: String, _ completion: @escaping @MainActor (Bool) -> Void) {
        let up = side == ">"
        let can = { [weak self] in self.map { $0.inRange && (up || $0.watchAppOpen) } ?? false }
        guard can() else {
            refused += 1
            return later { completion(false) }
        }
        guard let wire = try? WireValue(json: data), case .message(let message) = RemoteMessage.receive(wire) else {
            Issue.record("an unreadable message was sent")
            return
        }
        let n = counts[side + message.kind.rawValue, default: 0]
        counts[side + message.kind.rawValue] = n + 1
        let other = up ? phone : watch
        let arrive = { other.tell(.received(data)) }
        switch (up ? toPhone : toWatch)(message.kind, n) {
        case .none:
            later {
                guard can() else { return completion(false) }
                arrive()
                completion(true)
            }
        case .lose: later { completion(false) }
        case .loseAnswer:
            later {
                arrive()
                completion(false)
            }
        case .double:
            later {
                arrive()
                arrive()
                completion(true)
            }
        case .hold:
            held.append(arrive)
            later { completion(false) }
        }
    }

    private func later(_ body: @escaping @MainActor () -> Void) { Task { @MainActor in body() } }
}

/// On the wrist and unlocked.
@MainActor
final class Worn: WearerCheck {
    let isPossible = true
    func ask(_ answer: @escaping @MainActor (Bool) -> Void) { answer(true) }
    func stop() {}
}

@MainActor
final class MemoryStore: ClientStore {
    var data: Data?
    func loadRequest() -> Data? { data }
    func saveRequest(_ data: Data?) { self.data = data }
}

final class ScriptLinkClock: WatchLinkClock {
    let clock: ScriptClock
    init(_ clock: ScriptClock) { self.clock = clock }
    var now: LinkSeconds { clock.elapsed }
    var epoch: Int? { Int(clock.date.timeIntervalSince1970) }
    func schedule(after seconds: LinkSeconds, _ action: @escaping @MainActor () -> Void) -> any WatchLinkTimer {
        Never()
    }
    final class Never: WatchLinkTimer { func cancel() {} }
}

/// The phone app's real model over the scripted pump, and the watch's client, joined by both ends of the connection.
@MainActor
final class WatchLoop {
    let mock: MockPump
    let devices = PairedDevices()
    let store = MemoryStore()
    let model: AppModel
    let transport: AppleWatchTransport
    private(set) var watch: RemoteClient
    /// The screens over it, once a test asks for them (`useFlow`); they then have the clock.
    private(set) var flow: WatchFlow?
    private let directory: URL
    private let suite = "watchconnection-\(UUID().uuidString)"

    init(
        open: Bool = true, bolus: Bool = true, profile: ScriptedPump.Profile = .tslimX2(),
        configure: (ScriptedPump) -> Void = { _ in }
    ) async {
        mock = MockPump(origin: Date(timeIntervalSince1970: 1_800_000_000), profile: profile)
        mock.pump.glucose = (120, 1)
        configure(mock.pump)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var env = mock.environment(
            directory: directory, settings: UserDefaults(suiteName: suite)!, paired: true,
            historyStoreURL: directory.appendingPathComponent("history.store"),
            watchClock: ScriptLinkClock(mock.clock))
        let clock = mock.clock
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let woke = Counter()
        transport = AppleWatchTransport(session: devices.phone, clock: { clock.date }, calendar: utc) {
            woke.count += 1
        }
        let transport = transport
        env.makeAppleWatchTransport = { transport }
        model = AppModel(environment: env)
        watch = Self.client(devices, store, mock.clock)
        waker = woke
        await model.launch(appActive: false)
        model.settings.appleWatchBolusEnabled = bolus
        await model.settingsChanged()
        _ = await until { self.model.phoneBolusAvailability == nil }
        guard open else { return }
        watch.start()
        raiseWrist()
        if bolus { _ = await until { self.watch.startBlock == nil } } else { await run(5) }
    }

    private let waker: Counter
    /// How often a message from the watch kept the phone app awake.
    var phoneWakes: Int { waker.count }
    final class Counter { var count = 0 }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private static func client(_ devices: PairedDevices, _ store: MemoryStore, _ clock: ScriptClock) -> RemoteClient {
        RemoteClient(transport: PhoneConnection(session: devices.watch), store: store, appVersion: "test") {
            ClientTime(wall: Int(clock.date.timeIntervalSince1970), uptime: clock.elapsed)
        }
    }

    func raiseWrist() {
        devices.openWatchApp()
        watch.looking(true)
    }

    func dropWrist() {
        watch.looking(false)
        devices.closeWatchApp()
    }

    /// watchOS ended the app: only what it saved is left.
    func relaunchWatchApp() {
        dropWrist()
        watch = Self.client(devices, store, mock.clock)
        watch.start()
        raiseWrist()
    }

    func settle() async {
        for _ in 0..<300 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(5))
        for _ in 0..<300 { await Task.yield() }
    }

    func run(_ seconds: Int) async {
        for _ in 0..<seconds {
            mock.clock.advance(by: 1)
            await model.session.tick()
            for remote in model.remotes { remote.link.submit(.tick) }
            // A suspended app's clock doesn't tick.
            if devices.watchAppOpen { if let flow { flow.tick() } else { watch.tick() } }
            await settle()
        }
    }

    func until(_ limit: Int = 90, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<limit {
            if condition() { return true }
            await run(1)
        }
        return condition()
    }

    @discardableResult func useFlow() -> WatchFlow {
        let flow = WatchFlow(client: watch, wearer: Worn(), introSeen: { true }, sawIntro: {})
        self.flow = flow
        return flow
    }

    /// 1, 2, 3, with the clock moving as it does under a finger.
    func confirmInFlow() {
        for n in 1...3 {
            mock.clock.advance(by: 0.5)
            flow?.tick()
            flow?.tap(n)
        }
    }

    var initiated: Int { mock.pump.arrivals(of: InitiateBolusRequest.self).count }

    func arm(units milliunits: Int) {
        watch.beginBolus()
        watch.edit { draft, facts in
            draft.setMode(.units)
            draft.setUnits(milliunits, facts)
        }
        watch.arm()
    }

    @discardableResult func confirm() -> Bool {
        mock.clock.advance(by: 1)
        return watch.deliver()
    }

    func deliver(units milliunits: Int) {
        arm(units: milliunits)
        confirm()
    }
}

/// `#expect` for a call that changes the value it's made on, which the macro can't take apart.
func expect(_ value: Bool, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(value, comment, sourceLocation: sourceLocation)
}
