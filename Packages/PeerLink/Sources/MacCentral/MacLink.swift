@preconcurrency import CoreBluetooth
import Foundation
import Observation
import PeerLink
import RemoteProtocol
import WatchLink
import os

/// One paired Mac's link, or an empty place for one: its keys, its conversation (`PhoneEnd`) and its connection. A
/// transport under a `WatchLink` of its own, so a Mac that is slow or gone holds up no other. The radio is
/// `MacCentral`'s, which every link shares.
@Observable @MainActor
public final class MacLink: NSObject, WatchTransport {
    /// Its place among the Macs, from 0. What the app keeps for a Mac (its bolus switch, its place in the ledger) goes
    /// by this.
    public let slot: Int
    /// The paired Mac, or `nil`.
    public internal(set) var peer: PairedPeer?
    public private(set) var isAvailable = false

    @ObservationIgnored let store: PairedPeerStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored weak var central: MacCentral?
    @ObservationIgnored private var end = PhoneEnd()
    @ObservationIgnored private var inbox: [PhoneEnd.Input] = []
    @ObservationIgnored private var running = false
    /// What it looks for, while it does.
    @ObservationIgnored private(set) var service: CBUUID?
    @ObservationIgnored private(set) var mac: CBPeripheral?
    @ObservationIgnored private var toMac: CBCharacteristic?
    @ObservationIgnored private var wake: DispatchWorkItem?
    @ObservationIgnored private var handler: (@MainActor (WatchTransportEvent) -> Void)?
    /// Heard before the watch link started listening, as when iOS relaunched the app for a message.
    @ObservationIgnored private var early: [WatchTransportEvent] = []
    @ObservationIgnored private var sending: Int?
    @ObservationIgnored private let log = Logger(subsystem: "com.fabolus.app", category: "MacLink")

    init(slot: Int, store: PairedPeerStore, defaults: UserDefaults) {
        self.slot = slot
        self.store = store
        self.defaults = defaults
        super.init()
        peer = store.load()
        if let peer { feed(.peer(peer)) }
    }

    // MARK: What it remembers

    private var knownKey: String { slot == 0 ? "macPeripheralIdentifier" : "macPeripheralIdentifier-\(slot + 1)" }
    /// The paired Mac as this iPhone's Bluetooth knows it.
    var known: UUID? { defaults.string(forKey: knownKey).flatMap(UUID.init(uuidString:)) }
    private func remember(_ id: UUID?) { defaults.set(id?.uuidString, forKey: knownKey) }

    // MARK: Pairing, for `MacCentral`

    func beginPairing(_ exchange: PairingExchange) { feed(.beginPairing(exchange)) }
    func acceptCode() { feed(.acceptCode) }
    func endPairing() { feed(.endPairing) }

    /// Lets go of the Mac: its keys are gone from the phone, so nothing it says is taken again.
    func forget() {
        do { try store.save(nil) } catch {
            log.error("the paired Mac's keys weren't removed: \(String(describing: error), privacy: .public)")
        }
        remember(nil)
        peer = nil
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
    func feed(_ input: PhoneEnd.Input) {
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
        case .look(let id, let known):
            let service = CBUUID(nsuuid: id)
            self.service = service
            // Handed back by iOS, still connected.
            if let mac, mac.state == .connected { return connected() }
            central?.look(for: self, service: service, known: known ? self.known : nil)
        case .stopLooking:
            service = nil
            letGo()
            central?.scan()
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
            log.info("Mac \(self.slot + 1) is \(available ? "connected" : "gone", privacy: .public)")
            report(.deviceStatus(available ? .connected : .notConnected))
            if available { report(.characteristicsDiscovered) }
        case .message(let data):
            report((try? WireValue(json: data)).map(WatchTransportEvent.received) ?? .receivedUnreadable)
        case .sent(let send, let ok):
            if sending == send { sending = nil }
            report(.sendCompleted(send: send, ok ? .delivered : .transientFailure("the connection ended")))
        case .compare(let code, let name): central?.compare(code: code, name: name, on: self)
        case .pairingFailed(let error): central?.pairingFailed(error, on: self)
        case .paired(let new): keep(new)
        }
    }

    private func keep(_ new: PairedPeer) {
        do { try store.save(new) } catch {
            log.error("the paired Mac's keys weren't saved: \(String(describing: error), privacy: .public)")
            central?.pairingNotSaved(on: self)
            return feed(.peer(peer))
        }
        peer = new
        central?.paired(self)
        report(.paired(true))
    }

    // MARK: Its connection

    func take(_ peripheral: CBPeripheral) {
        mac = peripheral
        peripheral.delegate = self
    }

    /// Hands its Mac over to a pairing with that same Mac: the connection stays up, and this link is told it ended.
    func yield() {
        mac = nil
        toMac = nil
        service = nil
        feed(.disconnected)
    }

    private func letGo() {
        toMac = nil
        // Not scanned for until `PhoneEnd` looks again: at once, after a wait, or never for a Mac that was forgotten.
        service = nil
        guard let mac else { return }
        self.mac = nil
        central?.release(mac)
    }

    func connected() {
        guard let service, let mac else { return letGo() }
        mac.delegate = self
        feed(.connected)
        mac.discoverServices([service])
        central?.scan()
    }

    /// The connection ended, or couldn't be made.
    func ended() {
        letGo()
        feed(.disconnected)
    }

    /// The connection is no use: end it as if it had ended by itself.
    private func giveUp(_ why: String) {
        log.info("giving the connection up: \(why, privacy: .public)")
        ended()
    }

    private func ready() {
        guard let mac else { return }
        // Only a proven Mac's address is worth remembering, but a wrong one costs nothing: the scan runs beside it.
        remember(mac.identifier)
        // What fits one packet: a longer write goes in parts the Mac would have to join.
        feed(.ready(size: min(LinkService.maxChunk, mac.maximumWriteValueLength(for: .withoutResponse))))
    }

    private func isCurrent(_ peripheral: CBPeripheral) -> Bool { peripheral.identifier == mac?.identifier }
}

// The central's queue is the main one, so each callback is already on the main actor, in order.
extension MacLink: CBPeripheralDelegate {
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
            if notify.isNotifying { ready() } else { peripheral.setNotifyValue(true, for: notify) }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            guard characteristic.isNotifying else { return giveUp("not subscribed") }
            ready()
        }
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
