// The phone's Bluetooth end of the Mac link. It converts CoreBluetooth's callbacks to `PhoneEnd`'s inputs and its
// effects to CoreBluetooth calls, and gives the watch link a transport. It decides nothing: when to look, connect
// or give up, and who the other side is, are `PhoneEnd`'s.

@preconcurrency import CoreBluetooth
import Foundation
import Observation
import PeerLink
import RemoteProtocol
import WatchLink
import faBolusCore
import os

@Observable @MainActor
public final class MacCentral: NSObject, WatchTransport {
    /// Its own central's restore identifier: two centrals with one crash CoreBluetooth.
    public static let restoreIdentifier = "com.fabolus.app.mac-remote"

    /// The paired Mac, or `nil`.
    public private(set) var peer: PairedPeer?
    public private(set) var isAvailable = false
    /// Pairing under way or just failed, for its screen; `nil` when there's none.
    public private(set) var pairing: PairingProgress?
    /// Why Bluetooth can't be used, for Settings.
    public private(set) var bluetoothProblem: String?
    /// Another Mac was paired, or this one forgotten: what the user allowed the last one isn't the next one's.
    @ObservationIgnored public var onPeerChanged: () -> Void = {}

    @ObservationIgnored private let store: PairedPeerStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var end = PhoneEnd()
    @ObservationIgnored private var inbox: [PhoneEnd.Input] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var mac: CBPeripheral?
    @ObservationIgnored private var toMac: CBCharacteristic?
    @ObservationIgnored private var service: CBUUID?
    @ObservationIgnored private var wake: DispatchWorkItem?
    @ObservationIgnored private var handler: (@MainActor (WatchTransportEvent) -> Void)?
    /// Heard before the watch link started listening, as when iOS relaunched the app for a message.
    @ObservationIgnored private var early: [WatchTransportEvent] = []
    @ObservationIgnored private var sending: Int?
    @ObservationIgnored private let log = Logger(subsystem: "com.fabolus.app", category: "MacCentral")

    private static let knownKey = "macPeripheralIdentifier"

    /// Made at launch. With a Mac paired it takes up its central at once, so iOS can hand back a connection it
    /// kept; without one, Bluetooth isn't touched until the user pairs.
    public init(store: PairedPeerStore = PairedPeerStore(), defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        super.init()
        peer = store.load()
        if let peer {
            feed(.peer(peer))
            openCentral()
        }
    }

    private func openCentral() {
        guard central == nil else { return }
        var options: [String: Any] = [:]
        #if os(iOS)
        options[CBCentralManagerOptionRestoreIdentifierKey] = Self.restoreIdentifier
        #endif
        central = CBCentralManager(delegate: self, queue: .main, options: options)
    }

    // MARK: The user's side

    public func beginPairing(name: String) {
        pairing = .looking
        openCentral()
        feed(.beginPairing(PairingExchange(role: .phone, name: name)))
    }

    /// The user says the Mac shows the same code.
    public func acceptCode() {
        guard case .compare(let code, _) = pairing else { return }
        pairing = .waitingForOther(code: code)
        feed(.acceptCode)
    }

    public func endPairing() {
        pairing = nil
        feed(.endPairing)
    }

    /// Lets go of the Mac: its keys are gone from the phone, so nothing it says is taken again.
    public func forget() {
        do { try store.save(nil) } catch {
            log.error("the paired Mac's keys weren't removed: \(String(describing: error), privacy: .public)")
        }
        defaults.removeObject(forKey: Self.knownKey)
        peer = nil
        onPeerChanged()
        report(.paired(false))
        feed(.peer(nil))
    }

    // MARK: WatchTransport

    public func start(_ handler: @escaping @MainActor (WatchTransportEvent) -> Void) {
        self.handler = handler
        handler(.paired(peer != nil))
        handler(.deviceStatus(isAvailable ? .connected : peer == nil ? .unknown : .notConnected))
        if isAvailable { handler(.characteristicsDiscovered) }
        let waiting = early
        early = []
        for event in waiting { handler(event) }
    }

    public func transmit(_ message: WireValue, send: Int) {
        guard let data = try? JSONSerialization.data(withJSONObject: message.foundation) else {
            return report(.sendCompleted(send: send, .undeliverable("not JSON")))
        }
        sending = send
        feed(.send(data, token: send))
    }

    public func probeAppStatus(probe: Int) { report(.appStatus(installed: isAvailable ? true : nil, probe: probe)) }

    public func reregister() { feed(.startOver) }

    private func report(_ event: WatchTransportEvent) {
        if let handler { handler(event) } else { early.append(event) }
    }

    // MARK: The machine

    /// One input at a time: an effect that brings another input at once waits its turn.
    private func feed(_ input: PhoneEnd.Input) {
        inbox.append(input)
        guard !running else { return }
        running = true
        defer { running = false }
        while !inbox.isEmpty {
            for effect in end.handle(inbox.removeFirst(), now: LinkService.now) { perform(effect) }
        }
    }

    private func perform(_ effect: PhoneEnd.Effect) {
        switch effect {
        case .look(let id, let known): look(CBUUID(nsuuid: id), known: known)
        case .stopLooking:
            service = nil
            central?.stopScan()
            letGo()
        case .disconnect: letGo()
        case .write(let chunk):
            guard let mac, let toMac, mac.state == .connected else { return feed(.wrote(ok: false)) }
            mac.writeValue(chunk, for: toMac, type: .withResponse)
        case .wake(let seconds):
            wake?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.feed(.tick) } }
            wake = work
            // On the wall clock, which counts the phone's sleep as `LinkService.now` does.
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: work)
        case .event(let event): happened(event)
        }
    }

    private func happened(_ event: PhoneEnd.Event) {
        switch event {
        case .available(let available):
            isAvailable = available
            log.info("the Mac is \(available ? "connected" : "gone", privacy: .public)")
            report(.deviceStatus(available ? .connected : .notConnected))
            if available { report(.characteristicsDiscovered) }
        case .message(let data):
            report((try? WireValue(json: data)).map(WatchTransportEvent.received) ?? .receivedUnreadable)
        case .sent(let send, let ok):
            if sending == send { sending = nil }
            report(.sendCompleted(send: send, ok ? .delivered : .transientFailure("the connection ended")))
        case .compare(let code, let name): pairing = .compare(code: code, peerName: name)
        case .pairingFailed(let error): pairing = .failure(error)
        case .paired(let new): keep(new)
        }
    }

    private func keep(_ new: PairedPeer) {
        do { try store.save(new) } catch {
            log.error("the paired Mac's keys weren't saved: \(String(describing: error), privacy: .public)")
            pairing = .failed("The pairing couldn't be saved on this iPhone. Pair again.")
            return feed(.peer(peer))
        }
        defaults.removeObject(forKey: Self.knownKey)
        // Nothing queued for the last Mac goes to this one.
        if peer != nil { report(.paired(false)) }
        peer = new
        pairing = nil
        onPeerChanged()
        report(.paired(true))
    }

    // MARK: The radio

    private func look(_ service: CBUUID, known: Bool) {
        guard let central, central.state == .poweredOn else { return }
        self.service = service
        // Handed back by iOS, or connected already for something else (a Mac on the same Apple Account).
        if let mac, mac.state == .connected { return connected(mac) }
        if let there = central.retrieveConnectedPeripherals(withServices: [service]).first { return connect(there) }
        if known, let id = defaults.string(forKey: Self.knownKey).flatMap(UUID.init(uuidString:)),
            let last = central.retrievePeripherals(withIdentifiers: [id]).first
        {
            // Never times out, and wakes the app when the Mac comes back in range.
            connect(last)
        }
        // Beside it, in case the Mac goes by another address now.
        central.scanForPeripherals(withServices: [service])
    }

    private func connect(_ peripheral: CBPeripheral) {
        if let mac, mac.identifier != peripheral.identifier { central?.cancelPeripheralConnection(mac) }
        mac = peripheral
        peripheral.delegate = self
        central?.connect(peripheral)
    }

    private func letGo() {
        toMac = nil
        guard let mac else { return }
        self.mac = nil
        if mac.state != .disconnected { central?.cancelPeripheralConnection(mac) }
    }

    private func connected(_ peripheral: CBPeripheral) {
        guard let service else { return letGo() }
        central?.stopScan()
        peripheral.delegate = self
        feed(.connected)
        peripheral.discoverServices([service])
    }

    /// The connection is no use: end it as if it had ended by itself.
    private func giveUp(_ why: String) {
        log.info("giving the connection up: \(why, privacy: .public)")
        letGo()
        feed(.disconnected)
    }

    private func isCurrent(_ peripheral: CBPeripheral) -> Bool { peripheral.identifier == mac?.identifier }
}

// The central's queue is the main one, so each callback is already on the main actor, in order.
extension MacCentral: CBCentralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn: bluetoothProblem = nil
            case .poweredOff: bluetoothProblem = "Bluetooth is off"
            case .unauthorized: bluetoothProblem = "faBolus isn't allowed to use Bluetooth"
            default: bluetoothProblem = nil
            }
            feed(.bluetooth(on: central.state == .poweredOn))
        }
    }

    #if os(iOS)
    nonisolated public func centralManager(_ central: CBCentralManager, willRestoreState state: [String: Any]) {
        // Unsafe to the compiler only: this is called on the main queue, and nothing else has the peripheral yet.
        nonisolated(unsafe) let restored =
            (state[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
        MainActor.assumeIsolated {
            mac = restored
            restored?.delegate = self
        }
    }
    #endif

    nonisolated public func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any],
        rssi: NSNumber
    ) {
        MainActor.assumeIsolated {
            guard service != nil else { return }
            central.stopScan()
            connect(peripheral)
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return central.cancelPeripheralConnection(peripheral) }
            connected(peripheral)
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?
    ) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            letGo()
            feed(.disconnected)
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?
    ) {
        MainActor.assumeIsolated {
            // One let go of already has been told to the machine.
            guard isCurrent(peripheral) else { return }
            letGo()
            feed(.disconnected)
        }
    }
}

extension MacCentral: CBPeripheralDelegate {
    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            guard let found = peripheral.services?.first(where: { $0.uuid == service }) else {
                log.info("the Mac app isn't running")
                letGo()
                return feed(.notThere)
            }
            peripheral.discoverCharacteristics(
                [CBUUID(nsuuid: LinkService.toPhone), CBUUID(nsuuid: LinkService.toMac)], for: found)
        }
    }

    /// The Mac app quit, or was opened again, with the radio's connection still up.
    nonisolated public func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidated: [CBService]) {
        let gone = invalidated.map(\.uuid.uuidString)
        MainActor.assumeIsolated {
            guard isCurrent(peripheral), let service, gone.contains(service.uuidString) else { return }
            log.info("the Mac app went away")
            letGo()
            feed(.notThere)
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?
    ) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            let found = service.characteristics ?? []
            guard let write = found.first(where: { $0.uuid == CBUUID(nsuuid: LinkService.toMac) }),
                let notify = found.first(where: { $0.uuid == CBUUID(nsuuid: LinkService.toPhone) })
            else { return giveUp("not a faBolus Mac") }
            toMac = write
            if notify.isNotifying { ready(peripheral) } else { peripheral.setNotifyValue(true, for: notify) }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            guard characteristic.isNotifying else { return giveUp("not subscribed") }
            ready(peripheral)
        }
    }

    private func ready(_ peripheral: CBPeripheral) {
        // Only a proven Mac's address is worth remembering, but a wrong one costs nothing: the scan runs beside it.
        if pairing == nil { defaults.set(peripheral.identifier.uuidString, forKey: Self.knownKey) }
        // What fits one packet: a longer write goes in parts the Mac would have to join.
        feed(.ready(size: min(LinkService.maxChunk, peripheral.maximumWriteValueLength(for: .withoutResponse))))
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral), let value = characteristic.value else { return }
            feed(.received(value))
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            if error == nil, let sending { report(.sendProgress(send: sending)) }
            feed(.wrote(ok: error == nil))
        }
    }
}
