// The phone's Bluetooth end of its links to the paired Macs. One central, which iOS restores by its one identifier,
// shared by a link for each Mac (`MacLink`): it scans for whichever Macs are looked for, connects them, and gives each
// callback to the link whose Mac it is. Who a Mac is, and what is said to it, are `PhoneEnd`'s.

@preconcurrency import CoreBluetooth
import Foundation
import Observation
import PeerLink
import WatchLink
import os

@Observable @MainActor
public final class MacCentral: NSObject {
    /// Its own central's restore identifier: two centrals with one crash CoreBluetooth.
    public static let restoreIdentifier = "com.fabolus.app.mac-remote"
    /// How many Macs one iPhone may have.
    public static let limit = 4

    /// A link for each place, paired or empty.
    public let links: [MacLink]
    /// Pairing under way or just failed, for its screen; `nil` when there's none.
    public private(set) var pairing: PairingProgress?
    /// Why Bluetooth can't be used, for Settings.
    public private(set) var bluetoothProblem: String?
    /// A place got another Mac, or none: what the user allowed its last one isn't the next one's.
    @ObservationIgnored public var onPeerChanged: (_ slot: Int) -> Void = { _ in }

    @ObservationIgnored private var pairingLink: MacLink?
    @ObservationIgnored private var central: CBCentralManager?
    /// Handed back by iOS for no Mac known here: let go of once the radio is on.
    @ObservationIgnored private var strays: [CBPeripheral] = []

    public var paired: [MacLink] { links.filter { $0.peer != nil } }
    public var hasRoom: Bool { links.contains { $0.peer == nil } }

    /// Made at launch. With a Mac paired it takes up its central at once, so iOS can hand back a connection it
    /// kept; without one, Bluetooth isn't touched until the user pairs.
    public init(
        store: (Int) -> PairedPeerStore = { PairedPeerStore(slot: $0) }, defaults: UserDefaults = .standard
    ) {
        links = (0..<Self.limit).map { MacLink(slot: $0, store: store($0), defaults: defaults) }
        super.init()
        for link in links { link.central = self }
        if !paired.isEmpty { openCentral() }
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

    /// Pairs a Mac into the first empty place. Nothing happens with none left.
    public func beginPairing(name: String) {
        endPairing()
        guard let link = links.first(where: { $0.peer == nil }) else { return }
        pairingLink = link
        pairing = .looking
        openCentral()
        link.beginPairing(PairingExchange(role: .phone, name: name))
    }

    /// The user says the Mac shows the same code.
    public func acceptCode() {
        guard case .compare(let code, _) = pairing else { return }
        pairing = .waitingForOther(code: code)
        pairingLink?.acceptCode()
    }

    public func endPairing() {
        pairing = nil
        let link = pairingLink
        pairingLink = nil
        link?.endPairing()
        lookAgain()
    }

    public func forget(slot: Int) {
        guard links.indices.contains(slot) else { return }
        links[slot].forget()
        onPeerChanged(slot)
    }

    // MARK: What the pairing says

    func compare(code: String, name: String, on link: MacLink) {
        if link === pairingLink { pairing = .compare(code: code, peerName: name) }
    }

    func pairingFailed(_ error: PeerLinkError?, on link: MacLink) {
        guard link === pairingLink else { return }
        pairing = .failure(error)
        lookAgain()
    }

    func pairingNotSaved(on link: MacLink) {
        guard link === pairingLink else { return }
        pairing = .failed("The pairing couldn't be saved on this iPhone. Pair again.")
    }

    func paired(_ link: MacLink) {
        for old in MacPlace.before(link.slot, in: places) { forget(slot: old) }
        pairing = nil
        pairingLink = nil
        onPeerChanged(link.slot)
        lookAgain()
    }

    // MARK: The radio, for the links

    func look(for link: MacLink, service: CBUUID, known: UUID?) {
        guard let central, central.state == .poweredOn else { return }
        // Connected already for something else (a Mac on the same Apple Account).
        if let there = central.retrieveConnectedPeripherals(withServices: [service]).first {
            connect(there, for: link)
        } else if let known, let last = central.retrievePeripherals(withIdentifiers: [known]).first {
            // Never times out, and wakes the app when the Mac comes back in range.
            connect(last, for: link)
        }
        // Beside it, in case the Mac goes by another address now.
        scan()
    }

    /// Scans for every Mac still looked for. One scan at a time is all a central has.
    func scan() {
        guard let central, central.state == .poweredOn else { return }
        let wanted = links.filter { $0.mac?.state != .connected }.compactMap(\.service)
        if wanted.isEmpty { central.stopScan() } else { central.scanForPeripherals(withServices: wanted) }
    }

    /// Links left without their Mac while it was being paired again take it up.
    private func lookAgain() { for link in links where link.mac == nil { link.feed(.startOver) } }

    private func connect(_ peripheral: CBPeripheral, for link: MacLink) {
        let holder = links.first { $0 !== link && $0.mac?.identifier == peripheral.identifier }
        // Another place's own Mac, unless the user is pairing that Mac anew.
        guard holder == nil || link === pairingLink else { return }
        if let old = link.mac, old.identifier != peripheral.identifier { release(old) }
        // Held here before its old place is told, which looks for it again at once and must find it taken.
        link.take(peripheral)
        holder?.yield()
        if peripheral.state == .connected { link.connected() } else { central?.connect(peripheral) }
    }

    func release(_ peripheral: CBPeripheral) {
        guard peripheral.state != .disconnected else { return }
        // Another link's by now: its connection.
        guard !links.contains(where: { $0.mac?.identifier == peripheral.identifier }) else { return }
        central?.cancelPeripheralConnection(peripheral)
    }

    private var places: [MacPlace] {
        links.map {
            MacPlace(
                slot: $0.slot, isPaired: $0.peer != nil,
                looksFor: $0.mac?.state == .connected ? nil : $0.service?.uuidString, known: $0.known)
        }
    }

    private func link(of peripheral: CBPeripheral) -> MacLink? {
        links.first { $0.mac?.identifier == peripheral.identifier }
    }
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
            let on = central.state == .poweredOn
            if on {
                for stray in strays { release(stray) }
                strays = []
            }
            for link in links { link.feed(.bluetooth(on: on)) }
        }
    }

    #if os(iOS)
    nonisolated public func centralManager(_ central: CBCentralManager, willRestoreState state: [String: Any]) {
        // Unsafe to the compiler only: this is called on the main queue, and nothing else has the peripherals yet.
        nonisolated(unsafe) let restored =
            state[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        MainActor.assumeIsolated {
            for peripheral in restored {
                if let link = paired.first(where: { $0.known == peripheral.identifier }) {
                    link.take(peripheral)
                } else {
                    strays.append(peripheral)
                }
            }
        }
    }
    #endif

    nonisolated public func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any],
        rssi: NSNumber
    ) {
        let said = [CBAdvertisementDataServiceUUIDsKey, CBAdvertisementDataOverflowServiceUUIDsKey]
            .flatMap { (advertisementData[$0] as? [CBUUID] ?? []).map(\.uuidString) }
        MainActor.assumeIsolated {
            guard let slot = MacPlace.finding(said, in: places) else { return }
            connect(peripheral, for: links[slot])
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard let link = link(of: peripheral) else { return central.cancelPeripheralConnection(peripheral) }
            link.connected()
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?
    ) {
        MainActor.assumeIsolated { link(of: peripheral)?.ended() }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?
    ) {
        // One let go of already has been told to its link.
        MainActor.assumeIsolated { link(of: peripheral)?.ended() }
    }
}
