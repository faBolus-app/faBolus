import CFabolusLink
import Foundation
import PebblePump
import PumpSession
import RemoteProtocol
import TandemBLE
import TandemLink
import TandemMessages
import Testing
import WatchLink
import faBolusCore

@testable import PebbleLink
@testable import PebbleTransport

/// The transport over the real link, with the watch's own C code at the other end of a radio of ours.
@MainActor
@Suite struct PebbleRemoteTests {
    @Test func withoutAWatchBluetoothIsntTouched() {
        let rig = Rig()
        #expect(!rig.radio.isOn && rig.remote.watchName == nil && !rig.remote.isPaired)
        #expect(rig.remote.watches() == [Rig.watch])
        #expect(rig.radio.isOn)
    }

    @Test func pairingMakesItReachable() throws {
        let rig = Rig()
        rig.listen()
        try rig.pair()
        #expect(rig.remote.isPaired && rig.remote.status == .ready && rig.remote.pairing == nil)
        #expect(rig.remote.watchName == "Round")
        #expect(rig.link.paired && rig.link.connected && rig.link.shownReady)
    }

    /// Every new pairing and every way of letting go is told, for what the user allowed the last one.
    @Test func everyChangeOfWatchIsTold() throws {
        let rig = Rig()
        rig.listen()
        rig.remote.choose(Rig.watch)
        #expect(rig.changes == 1)
        try rig.pair()
        #expect(rig.changes == 2)
        rig.remote.choose(Rig.watch)
        #expect(rig.changes == 2 && rig.remote.isPaired, "the same watch again changes nothing")
        try rig.pair()
        #expect(rig.changes == 3 && rig.link.connected && rig.link.shownReady)
        rig.remote.forget()
        #expect(rig.changes == 4 && !rig.remote.isPaired && rig.remote.watchName == nil && !rig.link.paired)
        #expect(rig.secrets.value == nil)
    }

    @Test func aWrongCodeSaysSo() throws {
        let rig = Rig()
        rig.listen()
        rig.remote.choose(Rig.watch)
        rig.connect()
        let code = try rig.showCode()
        rig.remote.pair(code: code == "000000" ? "111111" : "000000")
        #expect(rig.remote.pairing == .trying)
        rig.run()
        #expect(rig.remote.pairing == .failed(PebbleRemote.words(.wrongCode)))
        #expect(!rig.remote.isPaired && rig.secrets.value == nil)
        rig.remote.endPairing()
        #expect(rig.remote.pairing == nil)
    }

    @Test(arguments: [("482913", "482913"), ("٤٨٢٩١٣", "482913"), ("48 29-137", "482913"), ("十a1", "1"), ("", "")])
    func aCodeIsTypedInAnyDigits(typed: String, code: String) { #expect(PebbleRemote.code(from: typed) == code) }

    @Test func pairingWithTheWatchAwaySaysSo() {
        let rig = Rig()
        rig.remote.choose(Rig.watch)
        rig.remote.pair(code: "123456")
        guard case .failed = rig.remote.pairing else {
            Issue.record("\(String(describing: rig.remote.pairing))")
            return
        }
    }

    @Test func messagesGoBothWays() throws {
        let rig = Rig()
        rig.listen()
        try rig.pair()
        let up: WireValue = .object(["k": .string("poll"), "n": .int(7)])
        try rig.fromWatch(up)
        rig.run()
        #expect(rig.received == [up])
        rig.remote.transmit(.object(["k": .string("status")]), send: 3)
        #expect(rig.completed.isEmpty)
        rig.run()
        #expect(rig.completed == [3: .delivered])
        #expect(rig.atWatch.filter { !WatchedPump.isOne($0) }.count == 1)
    }

    /// One send at a time. One asked for on top of it fails at once, and the first keeps its own answer.
    @Test func aSendOnTopOfAnotherDoesntTakeItsAnswer() throws {
        let rig = Rig()
        rig.listen()
        try rig.pair()
        rig.remote.transmit(.object(["k": .string("a")]), send: 1)
        rig.remote.transmit(.object(["k": .string("b")]), send: 2)
        guard case .transientFailure = rig.completed[2] else {
            Issue.record("\(rig.completed)")
            return
        }
        rig.run()
        #expect(rig.completed[1] == .delivered)
        rig.remote.transmit(.object(["k": .string(String(repeating: "x", count: 9000))]), send: 3)
        guard case .undeliverable = rig.completed[3] else {
            Issue.record("\(rig.completed)")
            return
        }
    }

    @Test func aDropFailsTheSendAndComesBack() throws {
        let rig = Rig()
        rig.listen()
        try rig.pair()
        rig.remote.transmit(.object(["k": .string("a")]), send: 1)
        rig.disconnect()
        guard case .transientFailure = rig.completed[1] else {
            Issue.record("\(rig.completed)")
            return
        }
        #expect(rig.remote.status == .away && !rig.link.connected && rig.link.paired)
        rig.remote.transmit(.object(["k": .string("b")]), send: 2)
        guard case .transientFailure = rig.completed[2] else {
            Issue.record("\(rig.completed)")
            return
        }
        rig.connect()
        rig.run()
        #expect(rig.link.connected && rig.link.shownReady)
        #expect(rig.changes == 2, "a reconnection isn't another watch")
    }

    /// The pump's messages share the link with the remote's, which go first.
    @Test func thePumpsMessagesGoOverTheSameLink() async throws {
        let rig = Rig()
        rig.listen()
        try rig.pair()
        #expect(rig.pumpAsks == [FCH_HELLO], "whoever has the pump")
        rig.remote.pump.connect(to: Rig.target, support: SupportMatrix())
        rig.run()
        #expect(rig.pumpAsks == [FCH_HELLO, FCH_HELLO])
        try rig.pumpState(phase: 6)
        rig.run()
        #expect(rig.remote.pump.phase == .ready && rig.received.isEmpty)
        let asked = (0..<3).map { _ in
            Task { await rig.remote.pump.send(ApiVersionRequest(), allowing: .read, deadline: 60) }
        }
        while rig.radio.frames.isEmpty { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        rig.remote.transmit(.object(["k": .string("status")]), send: 1)
        rig.run()
        #expect(rig.completed == [1: .delivered])
        #expect(rig.atWatch.count == 6)
        #expect(rig.atWatch.dropFirst(3).first?.first == UInt8(ascii: "{"), "after the one under way")
        rig.disconnect()
        for task in asked { #expect(await task.value == .unknown(.connectionLost)) }
        #expect(rig.remote.pump.phase == .connecting || rig.remote.pump.phase == .backingOff)
        rig.connect()
        #expect(rig.pumpAsks.filter { $0 == FCH_HELLO }.count == 3)
    }

    /// iOS relaunches the app for a message that arrives before the watch link listens.
    @Test func whatCameBeforeTheLinkListenedIsKept() throws {
        let rig = Rig()
        try rig.pair()
        let up: WireValue = .object(["k": .string("cancel")])
        try rig.fromWatch(up)
        rig.run()
        #expect(rig.received.isEmpty)
        rig.listen()
        #expect(rig.link.paired && rig.link.connected && rig.link.shownReady)
        #expect(rig.received == [up])
    }

    @Test func aRelaunchKeepsTheWatch() throws {
        let rig = Rig()
        try rig.pair()
        let again = PebbleRemote(radio: SilentRadio(), secrets: rig.secrets, defaults: rig.defaults, clock: rig.clock)
        #expect(again.isPaired && again.watchName == "Round" && again.status != .noWatch)
        // Settings gone with the app, the Keychain kept: another start.
        rig.defaults.removeObject(forKey: "pebbleWatchIdentifier")
        let fresh = PebbleRemote(radio: SilentRadio(), secrets: rig.secrets, defaults: rig.defaults, clock: rig.clock)
        #expect(!fresh.isPaired && fresh.watchName == nil)
    }

    /// The old key has to go first, or it would be the next watch's.
    @Test func aKeyThatWontGoKeepsTheWatch() throws {
        let rig = Rig()
        rig.listen()
        try rig.pair()
        rig.secrets.fails = true
        rig.remote.forget()
        #expect(rig.remote.isPaired && rig.remote.watchName == "Round")
        guard case .failed = rig.remote.pairing else {
            Issue.record("said nothing")
            return
        }
    }
}

private final class Secrets: SecretStore, @unchecked Sendable {
    var value: String?
    var fails = false
    func secret(for account: String) -> String? { value }
    func setSecret(_ value: String?, for account: String) throws {
        if fails { throw CocoaError(.fileWriteUnknown) }
        self.value = value
    }
}

private final class SilentRadio: WatchRadio {
    func start(_ handler: @escaping @MainActor (WatchRadioEvent) -> Void) {}
    func watches() -> [FoundWatch] { [] }
    func use(_ id: UUID?) {}
    func send(_ frame: Data) -> Bool { true }
}

@MainActor
private final class TestClock: PebbleWatchClock {
    var now: UInt64 = 1000
    var due: (at: UInt64, action: @MainActor () -> Void)?
    func set(_ time: UInt64?, _ action: @escaping @MainActor () -> Void) { due = time.map { ($0, action) } }
}

@MainActor
private final class TestRadio: WatchRadio {
    var handler: (@MainActor (WatchRadioEvent) -> Void)?
    var isOn: Bool { handler != nil }
    var frames: [Data] = []
    func start(_ handler: @escaping @MainActor (WatchRadioEvent) -> Void) {
        self.handler = handler
        handler(.power(.on))
    }
    func watches() -> [FoundWatch] { [Rig.watch] }
    func use(_ id: UUID?) {}
    func send(_ frame: Data) -> Bool {
        frames.append(frame)
        return true
    }
}

/// What the watch link makes of the events.
private struct Link {
    var paired = false
    var connected = false
    var shownReady = false
}

@MainActor
private final class Rig {
    static let watch = FoundWatch(id: UUID(uuidString: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")!, name: "Round")
    let radio = TestRadio()
    let secrets = Secrets()
    let clock = TestClock()
    let defaults: UserDefaults
    let remote: PebbleRemote
    private let suite = "pebble-\(UUID().uuidString)"
    private let far = LinkCore(role: .watch)
    private var toPhone: [Data] = []
    var changes = 0
    var link = Link()
    var received: [WireValue] = []
    var completed: [Int: WatchSendResult] = [:]
    var atWatch: [Data] = []

    init() {
        defaults = UserDefaults(suiteName: suite)!
        remote = PebbleRemote(radio: radio, secrets: secrets, defaults: defaults, clock: clock)
        remote.onPeerChanged = { [weak self] in self?.changes += 1 }
        far.send = { [weak self] frame in
            MainActor.assumeIsolated { self?.toPhone.append(frame) }
            return true
        }
        far.saveKey = { _ in true }
    }

    deinit { UserDefaults().removePersistentDomain(forName: suite) }

    func listen() {
        remote.start { [weak self] event in
            guard let self else { return }
            switch event {
            case .paired(let p):
                link.paired = p
                if !p { link = Link() }
            case .deviceStatus(let s):
                link.connected = s == .connected
                if s != .connected { link.shownReady = false }
            case .characteristicsDiscovered: link.shownReady = true
            case .sendCompleted(let send, let result): completed[send] = result
            case .received(let wire): received.append(wire)
            case .receivedUnreadable, .appStatus, .sendProgress: break
            }
        }
    }

    func connect() {
        far.connected(maxFrame: 244, now: clock.now)
        radio.handler?(.connected(maxFrame: 244))
        run()
    }

    func disconnect() {
        far.disconnected(now: clock.now)
        radio.frames = []
        toPhone = []
        radio.handler?(.disconnected)
    }

    func showCode() throws -> String {
        try far.pair(code: "482913", now: clock.now)
        return "482913"
    }

    func pair() throws {
        remote.choose(Self.watch)
        if remote.status == .away { connect() }
        remote.pair(code: try showCode())
        run()
        try #require(remote.isPaired)
    }

    static let target = PumpTarget(
        peripheralID: StoredPairing.watchedPumpID, model: .tslim, credentials: .legacy(code: ""))

    /// The pump's messages that reached the watch.
    var pumpAsks: [fch_kind] {
        atWatch.filter(WatchedPump.isOne).compactMap { data in
            [UInt8](data).withUnsafeBufferPointer {
                var m = fch_message()
                return fch_read($0.baseAddress, $0.count, &m) ? m.kind : nil
            }
        }
    }

    func pumpState(phase: UInt8) throws {
        var m = fch_message()
        m.kind = FCH_STATE
        m.state.version = UInt8(FCH_VERSION)
        (m.state.phase, m.state.model, m.state.connection, m.state.pump_clock) = (phase, 1, 1, 5000)
        var out = [UInt8](repeating: 0, count: Int(FCH_MAX))
        let len = fch_write(&m, &out)
        try far.send(Data(out.prefix(len)), now: clock.now)
    }

    func fromWatch(_ message: WireValue) throws {
        let data = try JSONSerialization.data(withJSONObject: message.foundation)
        try far.send(data, now: clock.now)
    }

    /// Passes frames both ways until none is left, a moment at a time.
    func run() {
        for _ in 0..<200 {
            let up = toPhone, down = radio.frames
            toPhone = []
            radio.frames = []
            for frame in down { far.receive(frame, now: clock.now) }
            for frame in up { radio.handler?(.received(frame)) }
            clock.now += 20
            far.tick(now: clock.now)
            for case .message(let m) in far.takeEvents() { atWatch.append(m) }
            if let due = clock.due, due.at <= clock.now {
                clock.due = nil
                due.action()
            }
        }
    }
}
