// The Pebble under the watch link, and under the pump when the watch holds it. It converts the link's events and
// messages, and holds what Settings shows. It decides nothing: connecting, pairing, sealing and sending again are PebbleLink's, and what to send is WatchLink's.

import Foundation
import Observation
import PebbleLink
import PebblePump
import RemoteProtocol
import WatchLink
import faBolusCore
import os

@Observable @MainActor
public final class PebbleRemote: WatchTransport {
    /// Its own central's restore identifier: two centrals with one crash CoreBluetooth.
    public static let restoreIdentifier = "com.fabolus.app.pebble"

    public enum Pairing: Equatable, Sendable {
        case trying
        case failed(String)
    }

    public private(set) var status = PebbleWatch.Status.noWatch
    /// The chosen watch, or `nil`.
    public private(set) var watchID: UUID?
    /// Its name.
    public private(set) var watchName: String?
    /// The chosen watch and this phone share a key.
    public private(set) var isPaired = false
    /// Pairing under way or just failed; `nil` when there's none.
    public private(set) var pairing: Pairing?
    /// Another watch or another pairing: what the user allowed the last one isn't the next one's.
    @ObservationIgnored public var onPeerChanged: () -> Void = {}
    /// The pump through this watch, for when it's the watch's.
    @ObservationIgnored public let pump: WatchedPump

    @ObservationIgnored private let watch: PebbleWatch
    @ObservationIgnored private let store: PebbleStore
    @ObservationIgnored private var handler: (@MainActor (WatchTransportEvent) -> Void)?
    /// Heard before the watch link started listening, as when iOS relaunched the app for a message.
    @ObservationIgnored private var early: [WatchTransportEvent] = []
    /// The link carries one message at a time.
    @ObservationIgnored private var sending: Outgoing?
    @ObservationIgnored private var waiting: [Outgoing] = []
    /// The session never has this many requests out.
    private static let maxWaiting = 64
    private struct Outgoing {
        let data: Data
        /// The watch link's number for it; nil for one of the pump's.
        let send: Int?
    }
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private let log = Logger(subsystem: "com.fabolus.app", category: "PebbleRemote")

    /// Made at launch. With a watch chosen it takes up its central at once, so iOS can hand back a connection it
    /// kept; without one, Bluetooth isn't touched until the user looks for a watch.
    public init(
        radio: any WatchRadio = BluetoothRadio(restorationID: PebbleRemote.restoreIdentifier),
        secrets: any SecretStore = KeychainSecretStore(service: PebbleStore.keychainService),
        defaults: UserDefaults = .standard, clock: any PebbleWatchClock = SystemPebbleWatchClock(),
        pump: WatchedPump = WatchedPump()
    ) {
        self.pump = pump
        store = PebbleStore(secrets: secrets, defaults: defaults)
        watch = PebbleWatch(radio: radio, store: store, clock: clock)
        pump.use(self)
        refresh()
        if store.watchID != nil { open() }
    }

    private func open() {
        guard !isOpen else { return }
        isOpen = true
        watch.start { [weak self] in self?.heard($0) }
    }

    private func refresh() {
        watchID = store.watchID
        watchName = watchID == nil ? nil : store.name ?? "Pebble"
        isPaired = watchID != nil && store.key != nil
    }

    // MARK: The user's side

    /// The watches to choose from: those with faBolus's firmware that this iPhone is connected to. Bluetooth takes
    /// a moment to come up the first time, so ask again.
    public func watches() -> [FoundWatch] {
        open()
        return watch.watchesToChooseFrom()
    }

    /// Uses this watch from now on; it has to be paired next.
    public func choose(_ found: FoundWatch) {
        guard found.id != store.watchID else { return }
        guard use(found.id) else { return }
        store.name = found.name
        refresh()
    }

    /// Lets go of the watch: its key is gone from the phone, so nothing it says is taken again.
    public func forget() {
        guard use(nil) else { return }
        store.name = nil
        refresh()
    }

    private func use(_ id: UUID?) -> Bool {
        open()
        guard watch.choose(id) else {
            pairing = .failed("The last watch's key couldn't be removed from this iPhone. Try again.")
            return false
        }
        pairing = nil
        early = []
        refresh()
        onPeerChanged()
        report(.paired(false))
        return true
    }

    /// The code in what was typed: up to six digits, whichever script the keyboard types them in.
    public static func code(from typed: String) -> String {
        typed.compactMap { $0.wholeNumberValue.flatMap { (0...9).contains($0) ? String($0) : nil } }
            .prefix(6).joined()
    }

    /// Pairs with the code the watch shows. The code is good for one try.
    public func pair(code: String) {
        pairing = .trying
        do { try watch.pair(code: code) } catch {
            pairing = .failed(
                error == .busy
                    ? "The watch is busy. Try again." : "The watch isn't connected. Bring it near and try again.")
        }
    }

    public func endPairing() {
        if pairing == .trying { watch.cancelPairing() }
        pairing = nil
    }

    // MARK: WatchTransport

    public func start(_ handler: @escaping @MainActor (WatchTransportEvent) -> Void) {
        self.handler = handler
        handler(.paired(isPaired))
        if status == .ready { connected() } else { handler(.deviceStatus(isPaired ? .notConnected : .unknown)) }
        let waiting = early
        early = []
        for event in waiting { handler(event) }
    }

    public func transmit(_ message: WireValue, send: Int) {
        guard let data = try? JSONSerialization.data(withJSONObject: message.foundation) else {
            return report(.sendCompleted(send: send, .undeliverable("not JSON")))
        }
        // The one before may still wait for its answer, which is then still its own.
        guard sending?.send == nil, !waiting.contains(where: { $0.send != nil }) else {
            return report(.sendCompleted(send: send, .transientFailure("busy")))
        }
        // Ahead of the pump's: those are reads, and this may be about a bolus.
        waiting.insert(Outgoing(data: data, send: send), at: 0)
        sendNext()
    }

    private func sendNext() {
        while sending == nil, !waiting.isEmpty {
            let next = waiting.removeFirst()
            sending = next
            do { try watch.send(next.data) } catch {
                sending = nil
                // The pump's requests end by themselves: with the session, or at their deadline.
                guard let send = next.send else { continue }
                let why = "\(error)"
                report(.sendCompleted(send: send, error == .badLength ? .undeliverable(why) : .transientFailure(why)))
            }
        }
    }

    public func probeAppStatus(probe: Int) {
        report(.appStatus(installed: status == .ready ? true : nil, probe: probe))
    }

    /// There's no registration: the link starts its own session again.
    public func reregister() {}

    // MARK: The link's events

    private func heard(_ event: PebbleWatch.Event) {
        switch event {
        case .status(let new):
            let was = status
            status = new
            log.info("the Pebble: \(String(describing: new), privacy: .public)")
            if new == .ready {
                connected()
                pump.watchSession(isUp: true)
            } else if was == .ready {
                waiting.removeAll { $0.send == nil }
                pump.watchSession(isUp: false)
                report(.deviceStatus(.notConnected))
            }
        case .message(let data) where WatchedPump.isOne(data): pump.received(data)
        case .message(let data):
            let event = (try? WireValue(json: data)).map(WatchTransportEvent.received) ?? .receivedUnreadable
            if let handler { handler(event) } else { early.append(event) }
        case .sent: finished(.delivered)
        case .notConfirmed: finished(.transientFailure("not confirmed"))
        case .paired:
            pairing = nil
            early = []
            refresh()
            onPeerChanged()
            // Nothing queued for the last pairing goes to this one.
            report(.paired(false))
            report(.paired(true))
            if status == .ready {
                connected()
                // Another session, though nothing was seen to end.
                waiting.removeAll { $0.send == nil }
                pump.watchSession(isUp: true)
            }
        case .pairFailed(let why): pairing = .failed(Self.words(why))
        }
    }

    private func finished(_ result: WatchSendResult) {
        guard let done = sending else { return }
        sending = nil
        if let send = done.send { report(.sendCompleted(send: send, result)) }
        sendNext()
    }

    private func connected() {
        report(.deviceStatus(.connected))
        report(.characteristicsDiscovered)
    }

    /// Before the watch link listens there's nobody to tell: `start` says how things are.
    private func report(_ event: WatchTransportEvent) { handler?(event) }

    static func words(_ why: LinkCore.PairFailure) -> String {
        switch why {
        case .wrongCode: return "That isn't the code the watch showed. Get a new code on the watch."
        case .timedOut: return "The watch didn't answer. Get a new code on the watch."
        case .disconnected: return "The watch disconnected. Get a new code on the watch."
        case .notOpen: return "The watch isn't showing a code. Open faBolus on the watch to get one."
        case .notSaved: return "The pairing couldn't be saved on this iPhone. Get a new code on the watch."
        case .broken: return "Pairing went wrong. Get a new code on the watch."
        }
    }
}

extension PebbleRemote: WatchedPumpCarrier {
    public func carry(_ message: Data) -> Bool {
        guard status == .ready, waiting.count < Self.maxWaiting else { return false }
        waiting.append(Outgoing(data: message, send: nil))
        sendNext()
        return true
    }
}

/// The chosen watch in the settings, and its key in the Keychain.
@MainActor
public final class PebbleStore: PebbleWatchStore {
    nonisolated public static let keychainService = "com.fabolus.app.pebblelink"
    private static let account = "link-key"
    private static let idKey = "pebbleWatchIdentifier"
    private static let nameKey = "pebbleWatchName"
    private let secrets: any SecretStore
    private let defaults: UserDefaults

    init(secrets: any SecretStore, defaults: UserDefaults) {
        self.secrets = secrets
        self.defaults = defaults
    }

    public var watchID: UUID? {
        get { defaults.string(forKey: Self.idKey).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: Self.idKey) }
    }
    var name: String? {
        get { defaults.string(forKey: Self.nameKey) }
        set { defaults.set(newValue, forKey: Self.nameKey) }
    }
    public var key: Data? { secrets.secret(for: Self.account).flatMap { Data(base64Encoded: $0) } }
    public func saveKey(_ key: Data?) -> Bool {
        do { try secrets.setSecret(key?.base64EncodedString(), for: Self.account) } catch { return false }
        return true
    }
}
