import Foundation
import MacContent
import RemoteContent
import PumpScript
import RemoteProtocol
import TandemMessages
import Testing
import WatchLink
import faBolusCore

@testable import PhoneApp
@testable import RemoteClient

/// The wire between the Mac and the phone, which a test can make lose, double or hold back messages.
@MainActor
final class Wire: WatchTransport, ClientTransport {
    enum Fault { case none, lose, double, hold }
    /// What happens to each message, by kind and how many of that kind went before.
    var toPhone: (RemoteMessage.Kind, Int) -> Fault = { _, _ in .none }
    var toRemote: (RemoteMessage.Kind, Int) -> Fault = { _, _ in .none }
    private var counts: [String: Int] = [:]
    private var held: [() -> Void] = []
    private var phone: (@MainActor (WatchTransportEvent) -> Void)?
    private var remote: (@MainActor (ClientTransportEvent) -> Void)?
    private(set) var connected = false
    /// Rewrites a message on its way to the Mac.
    var changeForRemote: (WireValue) -> WireValue = { $0 }
    var polls: Int { counts[">poll", default: 0] }

    func start(_ handler: @escaping @MainActor (WatchTransportEvent) -> Void) { phone = handler }
    func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void) { remote = handler }
    func probeAppStatus(probe: Int) {}
    func reregister() {}

    func connect() {
        connected = true
        phone?(.paired(true))
        phone?(.deviceStatus(.connected))
        phone?(.characteristicsDiscovered)
        remote?(.connected(true))
    }

    func disconnect() {
        connected = false
        phone?(.deviceStatus(.notConnected))
        remote?(.connected(false))
    }

    func releaseHeld() {
        let all = held
        held = []
        for deliver in all { deliver() }
    }

    private func kind(_ wire: WireValue) -> RemoteMessage.Kind? {
        if case .message(let m) = RemoteMessage.receive(wire) { m.kind } else { nil }
    }

    private func carry(
        _ wire: WireValue, _ side: String, _ fault: (RemoteMessage.Kind, Int) -> Fault, _ deliver: @escaping () -> Void
    ) {
        guard let kind = kind(wire) else { return deliver() }
        let n = counts[side + kind.rawValue, default: 0]
        counts[side + kind.rawValue] = n + 1
        switch fault(kind, n) {
        case .none: deliver()
        case .lose: break
        case .double:
            deliver()
            deliver()
        case .hold: held.append(deliver)
        }
    }

    func transmit(_ message: WireValue, send: Int) {
        let phone = phone
        guard connected else {
            Task { @MainActor in phone?(.sendCompleted(send: send, .transientFailure("not connected"))) }
            return
        }
        let message = changeForRemote(message)
        carry(message, "<", toRemote) { [remote] in Task { @MainActor in remote?(.received(message)) } }
        Task { @MainActor in phone?(.sendCompleted(send: send, .delivered)) }
    }

    func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard connected else { return false }
        carry(message, ">", toPhone) { [phone] in Task { @MainActor in phone?(.received(message)) } }
        Task { @MainActor in completion(true) }
        return true
    }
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

/// The phone app's real model over the scripted pump, and the Mac's client, joined by `wire`.
@MainActor
final class Loop {
    let mock: MockPump
    let wire = Wire()
    let store = MemoryStore()
    let model: AppModel
    private(set) var mac: RemoteClient
    private let directory: URL
    private let suite = "remoteclient-\(UUID().uuidString)"

    init(configure: (ScriptedPump) -> Void = { _ in }) async {
        mock = MockPump(origin: Date(timeIntervalSince1970: 1_800_000_000), profile: .tslimX2())
        mock.pump.glucose = (120, 1)
        configure(mock.pump)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var env = mock.environment(
            directory: directory, settings: UserDefaults(suiteName: suite)!, paired: true,
            historyStoreURL: directory.appendingPathComponent("history.store"),
            watchClock: ScriptLinkClock(mock.clock))
        let wire = wire
        env.makeMacTransports = { [wire] }
        model = AppModel(environment: env)
        mac = Self.client(wire, store, mock.clock)
        await model.launch(appActive: false)
        model.settings.macsMayBolus = [0]
        await model.settingsChanged()
        mac.start()
        wire.connect()
        _ = await until { self.model.phoneBolusAvailability == nil && self.mac.config?.bolusEnabled == true }
        mac.panel(open: true)
        _ = await until { self.mac.startBlock == nil }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private static func client(_ wire: Wire, _ store: MemoryStore, _ clock: ScriptClock) -> RemoteClient {
        RemoteClient(transport: wire, store: store, appVersion: "test") {
            ClientTime(wall: Int(clock.date.timeIntervalSince1970), uptime: clock.elapsed)
        }
    }

    /// The Mac app quit and opened again: only what it saved is left.
    func relaunchMac() {
        wire.disconnect()
        mac = Self.client(wire, store, mock.clock)
        mac.start()
        wire.connect()
        mac.panel(open: true)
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
            mac.tick()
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

    var initiated: Int { mock.pump.arrivals(of: InitiateBolusRequest.self).count }

    func deliver(units milliunits: Int) {
        mac.beginBolus()
        mac.edit { draft, facts in
            draft.setMode(.units)
            draft.setUnits(milliunits, facts)
        }
        mac.arm()
        confirm()
    }

    /// Confirms the dose once it has been up long enough to be read.
    @discardableResult func confirm() -> Bool {
        mock.clock.advance(by: 1)
        return mac.deliver()
    }
}

/// The Mac's whole side against the phone's, over an unreliable wire.
@MainActor
@Suite(.serialized) struct PhoneLoopTests {
    @Test func aCarbBolusIsTheDoseTheMacShowed() async throws {
        let loop = await Loop { $0.glucose = (190, 1) }
        #expect(loop.mac.startBlock == nil)
        loop.mac.beginBolus()
        loop.mac.edit { $0.setFood(30, $1) }
        // No dose, and no question, until the pump's settings and IOB have come and its reading is checked.
        #expect(await loop.until { loop.mac.draft?.question(loop.mac.facts) != nil })
        let question = try #require(loop.mac.draft?.question(loop.mac.facts))
        loop.mac.edit { _ = $0.answer(question, yes: true, $1) }
        let shown = try #require(loop.mac.draft?.dose(loop.mac.facts))
        #expect(loop.mac.arm() && loop.confirm())
        #expect(await loop.until { loop.mac.sent?.stage == .phone(.delivering) })
        #expect(loop.initiated == 1)
        #expect(loop.mock.pump.activeBolus != nil)
        #expect(loop.mac.sent?.requestedMilliunits == shown)
        #expect(await loop.until { loop.mac.status?.payload.activeBolus?.requestedMilliunits == shown })
        await loop.model.shutdown()
    }

    /// One click confirms, so the click that brought the dose up mustn't: not doubled, nor when the clock the screen
    /// draws by is a second behind.
    @Test func aDoseJustShownIsNeverSent() async {
        let loop = await Loop()
        loop.mac.beginBolus()
        loop.mac.edit { draft, facts in
            draft.setMode(.units)
            draft.setUnits(500, facts)
        }
        loop.mock.clock.advance(by: 0.9)
        #expect(loop.mac.arm())
        #expect(!loop.mac.deliver())
        loop.mock.clock.advance(by: 0.5)
        #expect(!loop.mac.deliver())
        #expect(loop.mac.sent == nil && loop.mac.armed?.milliunits == 500, "it stays up to be confirmed")
        loop.mock.clock.advance(by: 0.5)
        #expect(loop.mac.deliver())
        #expect(!loop.mac.deliver(), "nor twice")
        #expect(await loop.until { loop.mac.sent?.stage == .phone(.delivering) })
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    /// How this Mac's bolus ended is said for a minute, and never over one that is going.
    @Test func aResultIsSaidForAMinute() async {
        let loop = await Loop()
        loop.deliver(units: 500)
        #expect(await loop.until(60) { loop.mac.sent?.stage == .phone(.delivered) })
        #expect(await loop.until { loop.mac.status?.payload.activeBolus == nil })
        #expect(BolusWords.line(loop.mac)?.text == "Delivered 0.50 U")
        await loop.run(61)
        #expect(BolusWords.line(loop.mac) == nil)
        await loop.model.shutdown()
    }

    /// The first two copies of the request and its first answers are lost: it still goes in once, and the Mac
    /// learns how it ended.
    @Test func aLostRequestAndLostAnswersStillGiveOneBolus() async {
        let loop = await Loop()
        loop.wire.toPhone = { kind, n in kind == .bolus && n < 2 ? .lose : .none }
        loop.wire.toRemote = { kind, n in kind == .bolusOutcome && n < 3 ? .lose : .none }
        loop.deliver(units: 500)
        #expect(await loop.until(150) { loop.mac.sent?.stage == .phone(.delivered) })
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    @Test func doubledMessagesGiveOneBolus() async {
        let loop = await Loop()
        loop.wire.toPhone = { _, _ in .double }
        loop.wire.toRemote = { _, _ in .double }
        loop.deliver(units: 500)
        #expect(await loop.until(150) { loop.mac.sent?.stage == .phone(.delivered) })
        await loop.run(5)
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    /// Outcomes held back and let go late, out of order, never take the request back.
    @Test func lateOutcomesNeverTakeTheRequestBack() async {
        let loop = await Loop()
        loop.wire.toRemote = { kind, n in kind == .bolusOutcome && n < 2 ? .hold : .none }
        loop.deliver(units: 500)
        #expect(await loop.until(150) { loop.mac.sent?.stage == .phone(.delivered) })
        loop.wire.releaseHeld()
        await loop.run(2)
        #expect(loop.mac.sent?.stage == .phone(.delivered))
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    /// A request held up past two minutes is refused by the phone, however it got there.
    @Test func aRequestThatArrivesLateIsNeverDelivered() async {
        let loop = await Loop()
        loop.wire.toPhone = { kind, _ in kind == .bolus ? .hold : .none }
        loop.deliver(units: 500)
        await loop.run(125)
        loop.wire.releaseHeld()
        await loop.run(20)
        #expect(loop.initiated == 0)
        #expect(loop.mac.sent?.stage == .phone(.failed))
        await loop.model.shutdown()
    }

    @Test func cancelStopsIt() async {
        let loop = await Loop()
        loop.deliver(units: 5000)
        #expect(await loop.until { loop.mock.pump.activeBolus != nil })
        #expect(loop.mac.canCancel)
        loop.mac.cancelBolus()
        #expect(await loop.until { loop.mac.sent?.stage == .phone(.stopped) })
        #expect(loop.mock.pump.activeBolus == nil && loop.mac.cancel == nil)
        await loop.model.shutdown()
    }

    /// The request is lost, the user cancels, and nothing goes in: not from a later copy, nor after the Mac app
    /// is opened again.
    @Test func aCancelledRequestIsNeverSentAgain() async {
        let loop = await Loop()
        loop.wire.toPhone = { kind, _ in kind == .bolus ? .lose : .none }
        loop.deliver(units: 500)
        await loop.run(2)
        loop.mac.cancelBolus()
        loop.wire.toPhone = { _, _ in .none }
        await loop.run(15)
        loop.relaunchMac()
        await loop.run(30)
        #expect(loop.initiated == 0)
        await loop.model.shutdown()
    }

    /// The Mac app quits with its bolus going in: opened again, it says how it ended, and sends nothing twice.
    @Test func theMacAsksAboutItsBolusAfterARestart() async {
        let loop = await Loop()
        loop.deliver(units: 1000)
        #expect(await loop.until { loop.mac.sent?.stage == .phone(.delivering) })
        loop.relaunchMac()
        #expect(loop.mac.sent?.stage == .phone(.delivering))
        #expect(await loop.until(200) { loop.mac.sent?.stage == .phone(.delivered) })
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    /// The phone asks about something before a dose goes. Going on sends the same dose as a new request that says
    /// so, after a new confirmation; nothing goes before it.
    @Test func thePhonesQuestionIsAnsweredFromTheMac() async throws {
        let loop = await Loop { $0.reservoirUnits = 1 }
        loop.deliver(units: 500)
        #expect(await loop.until { loop.mac.sent?.stage == .phone(.failed) })
        #expect(loop.mac.sent?.confirm == [.lowInsulin])
        #expect(loop.initiated == 0)
        #expect(loop.mac.goOn())
        #expect(loop.mac.armed?.milliunits == 500 && loop.mac.armed?.confirmed == [.lowInsulin])
        #expect(loop.confirm())
        #expect(await loop.until { loop.mac.sent?.stage == .phone(.delivering) })
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    /// Settings this app can't read, from a newer phone: it says to update the Mac app, and doesn't ask for them
    /// again every second.
    @Test func settingsItCantReadAreAskedForOnce() async {
        let loop = await Loop()
        loop.wire.changeForRemote = { wire in
            guard case .object(var message) = wire, message["kind"] == .string("config"),
                case .object(var payload)? = message["payload"]
            else { return wire }
            payload["details"] = .array([.string("fromTheFuture")])
            message["payload"] = .object(payload)
            return .object(message)
        }
        loop.model.settings.carbIncrement = 10
        await loop.model.settingsChanged()
        await loop.run(3)
        #expect(loop.mac.startBlock == .remoteTooOld)
        let before = loop.wire.polls
        await loop.run(30)
        #expect(loop.wire.polls - before <= 3)
        await loop.model.shutdown()
    }

    /// Out of reach, or with bolusing turned off on the phone, the Mac offers no bolus and sends none.
    @Test func itOffersNoBolusItCantAskFor() async {
        let loop = await Loop()
        loop.mac.beginBolus()
        loop.mac.edit { draft, facts in
            draft.setMode(.units)
            draft.setUnits(500, facts)
        }
        #expect(loop.mac.arm())
        loop.model.settings.macsMayBolus = []
        await loop.model.settingsChanged()
        await loop.run(3)
        #expect(loop.mac.startBlock == .off)
        #expect(!loop.mac.deliver(), "reviewed before it was turned off")
        loop.wire.disconnect()
        #expect(loop.mac.startBlock == .phoneNotConnected)
        loop.mac.cancelBolus()
        #expect(loop.mac.cancel == .notSent)
        await loop.run(3)
        #expect(loop.initiated == 0)
        await loop.model.shutdown()
    }
}
