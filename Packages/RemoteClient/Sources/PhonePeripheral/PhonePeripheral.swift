// The Mac's Bluetooth end of the link to the phone. It converts CoreBluetooth's callbacks to `MacEnd`'s inputs and
// its effects to CoreBluetooth calls, and gives `RemoteClient` a transport. Who the other side is, and what is said
// to it, are `MacEnd`'s.

@preconcurrency import CoreBluetooth
import Foundation
import Observation
import PeerLink
import RemoteClient
import RemoteProtocol
import faBolusCore
import os

@Observable @MainActor
public final class PhonePeripheral: NSObject, ClientTransport {
    /// The paired iPhone, or `nil`.
    public private(set) var peer: PairedPeer?
    public private(set) var isAvailable = false
    public private(set) var pairing: PairingProgress?
    public private(set) var bluetoothProblem: String?
    /// Another iPhone was paired, or this one forgotten: what this Mac holds is the last one's.
    @ObservationIgnored public var onPeerChanged: () -> Void = {}

    @ObservationIgnored private let store: PairedPeerStore
    @ObservationIgnored private var end = MacEnd()
    @ObservationIgnored private var inbox: [MacEnd.Input] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var manager: CBPeripheralManager?
    @ObservationIgnored private var toPhone: CBMutableCharacteristic?
    @ObservationIgnored private var centrals: [UUID: CBCentral] = [:]
    /// A chunk the radio had no room for, to give it again.
    @ObservationIgnored private var refused: [(chunk: Data, to: UUID)] = []
    @ObservationIgnored private var wake: DispatchWorkItem?
    @ObservationIgnored private var handler: (@MainActor (ClientTransportEvent) -> Void)?
    @ObservationIgnored private var completions: [Int: @MainActor (Bool) -> Void] = [:]
    @ObservationIgnored private var nextToken = 0
    @ObservationIgnored private let log = Logger(subsystem: "com.fabolus.app.mac", category: "PhonePeripheral")

    public init(store: PairedPeerStore = PairedPeerStore()) {
        self.store = store
        super.init()
        peer = store.load()
    }

    private func openManager() {
        guard manager == nil else { return }
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    // MARK: The user's side

    public func beginPairing(name: String) {
        pairing = .looking
        openManager()
        feed(.beginPairing(PairingExchange(role: .mac, name: name)))
    }

    /// The user says the iPhone shows the same code.
    public func acceptCode() {
        guard case .compare(let code, _) = pairing else { return }
        pairing = .waitingForOther(code: code)
        feed(.acceptCode)
    }

    public func endPairing() {
        pairing = nil
        feed(.endPairing)
    }

    public func forget() {
        do { try store.save(nil) } catch {
            log.error("the paired iPhone's keys weren't removed: \(String(describing: error), privacy: .public)")
        }
        peer = nil
        onPeerChanged()
        feed(.peer(nil))
    }

    // MARK: ClientTransport

    public func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void) {
        self.handler = handler
        guard let peer else { return }
        feed(.peer(peer))
        openManager()
    }

    public func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard isAvailable, let data = try? JSONSerialization.data(withJSONObject: message.foundation) else {
            return false
        }
        nextToken += 1
        completions[nextToken] = completion
        feed(.send(data, token: nextToken))
        return true
    }

    // MARK: The machine

    private func feed(_ input: MacEnd.Input) {
        inbox.append(input)
        guard !running else { return }
        running = true
        defer { running = false }
        while !inbox.isEmpty {
            for effect in end.handle(inbox.removeFirst(), now: LinkService.now) { perform(effect) }
        }
    }

    private func perform(_ effect: MacEnd.Effect) {
        switch effect {
        case .advertise(let id): advertise(id.map { CBUUID(nsuuid: $0) })
        case .send(let chunk, let id): give(chunk, to: id)
        case .wake(let seconds):
            wake?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.feed(.tick) } }
            wake = work
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: work)
        case .event(let event): happened(event)
        }
    }

    private func happened(_ event: MacEnd.Event) {
        switch event {
        case .available(let available):
            isAvailable = available
            log.info("the iPhone is \(available ? "connected" : "gone", privacy: .public)")
            handler?(.connected(available))
        case .message(let data): if let wire = try? WireValue(json: data) { handler?(.received(wire)) }
        case .sent(let token, let ok): completions.removeValue(forKey: token)?(ok)
        case .compare(let code, let name): pairing = .compare(code: code, peerName: name)
        case .pairingFailed(let error): pairing = .failure(error)
        case .paired(let new):
            do { try store.save(new) } catch {
                log.error("the paired iPhone's keys weren't saved: \(String(describing: error), privacy: .public)")
                pairing = .failed("The pairing couldn't be saved on this Mac. Pair again.")
                return feed(.peer(peer))
            }
            peer = new
            pairing = nil
            onPeerChanged()
        }
    }

    // MARK: The radio

    private func advertise(_ service: CBUUID?) {
        guard let manager, manager.state == .poweredOn else { return }
        manager.stopAdvertising()
        manager.removeAllServices()
        refused = []
        toPhone = nil
        guard let service else { return }
        let notify = CBMutableCharacteristic(
            type: CBUUID(nsuuid: LinkService.toPhone), properties: [.notify], value: nil, permissions: [.readable])
        let write = CBMutableCharacteristic(
            type: CBUUID(nsuuid: LinkService.toMac), properties: [.write], value: nil, permissions: [.writeable])
        let published = CBMutableService(type: service, primary: true)
        published.characteristics = [notify, write]
        toPhone = notify
        manager.add(published)
    }

    private func give(_ chunk: Data, to id: UUID) {
        guard let manager, let toPhone, let central = centrals[id] else { return }
        if refused.isEmpty, manager.updateValue(chunk, for: toPhone, onSubscribedCentrals: [central]) {
            feed(.sentChunk(id))
        } else {
            refused.append((chunk, id))
        }
    }
}

// The manager's queue is the main one, so each callback is already on the main actor, in order.
extension PhonePeripheral: CBPeripheralManagerDelegate {
    nonisolated public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated {
            switch peripheral.state {
            case .poweredOff: bluetoothProblem = "Bluetooth is off"
            case .unauthorized:
                bluetoothProblem = "Allow faBolus in System Settings › Privacy & Security › Bluetooth"
            case .unsupported: bluetoothProblem = "This Mac can't use Bluetooth this way"
            default: bluetoothProblem = nil
            }
            centrals = [:]
            refused = []
            feed(.bluetooth(on: peripheral.state == .poweredOn))
        }
    }

    nonisolated public func peripheralManager(
        _ peripheral: CBPeripheralManager, didAdd service: CBService, error: (any Error)?
    ) {
        MainActor.assumeIsolated {
            if let error { log.error("service not published: \(String(describing: error), privacy: .public)") }
            // Only once it's there to be found.
            peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [service.uuid]])
        }
    }

    nonisolated public func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic
    ) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == toPhone?.uuid else { return }
            centrals[central.identifier] = central
            refused.removeAll { $0.to == central.identifier }
            feed(
                .subscribed(central.identifier, size: min(LinkService.maxChunk, central.maximumUpdateValueLength)))
        }
    }

    nonisolated public func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        MainActor.assumeIsolated {
            centrals[central.identifier] = nil
            refused.removeAll { $0.to == central.identifier }
            feed(.unsubscribed(central.identifier))
        }
    }

    nonisolated public func peripheralManager(
        _ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]
    ) {
        guard let first = requests.first else { return }
        // A write that doesn't fit one packet comes in parts, which this side never asked for.
        guard requests.allSatisfy({ $0.offset == 0 }) else {
            return peripheral.respond(to: first, withResult: .invalidOffset)
        }
        peripheral.respond(to: first, withResult: .success)
        let writes = requests.compactMap { request in request.value.map { (request.central.identifier, $0) } }
        MainActor.assumeIsolated {
            for (id, value) in writes { feed(.received(id, value)) }
        }
    }

    nonisolated public func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated {
            let again = refused
            refused = []
            for (chunk, id) in again { give(chunk, to: id) }
        }
    }
}
