import CoreBluetooth
import Foundation

/// A watch with the faBolus service that this iPhone is connected to, through Pebble's app as a rule.
public struct FoundWatch: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let name: String?
    public init(id: UUID, name: String?) {
        self.id = id
        self.name = name
    }
}

public enum WatchRadioEvent: Sendable, Hashable {
    public enum Power: Sendable, Hashable { case unknown, on, off, notAllowed }
    case power(Power)
    /// The service is found and listened to: frames can go, up to this long.
    case connected(maxFrame: Int)
    case disconnected
    /// Connected, but the watch has no faBolus service, or won't let this phone use it.
    case noService
    case received(Data)
    /// There's room for frames again.
    case ready
}

/// The Bluetooth under the link. Tests put a watch in its place.
@MainActor
public protocol WatchRadio: AnyObject {
    func start(_ handler: @escaping @MainActor (WatchRadioEvent) -> Void)
    /// The watches to choose from.
    func watches() -> [FoundWatch]
    /// Connects to this watch and stays with it, however long it's away; nil lets go.
    func use(_ id: UUID?)
    /// False when there's no room now; `.ready` follows.
    func send(_ frame: Data) -> Bool
}

/// CoreBluetooth under the link. It keeps nothing but the handles: what to send and when is the link's.
@MainActor
public final class BluetoothRadio: NSObject, WatchRadio {
    static let service = CBUUID(string: "FAB01000-5D3C-4B1E-9C2A-7E0A4C1D88E6")
    static let toPhone = CBUUID(string: "FAB01001-5D3C-4B1E-9C2A-7E0A4C1D88E6")
    static let toWatch = CBUUID(string: "FAB01002-5D3C-4B1E-9C2A-7E0A4C1D88E6")
    /// How long to wait after iOS gives up on a connection. An attempt itself never times out.
    private static let retrySeconds = 5.0
    /// How long to wait before asking again for a watch that iOS doesn't know.
    private static let lookAgainSeconds = 60.0

    private let restorationID: String?
    private var central: CBCentralManager?
    private var handler: (@MainActor (WatchRadioEvent) -> Void)?
    private var wanted: UUID?
    private var peripheral: CBPeripheral?
    private var writeTo: CBCharacteristic?
    private var isListening = false
    private var retryTask: Task<Void, Never>?

    /// - Parameter restorationID: lets iOS start the app again for the watch. Each central in an app needs
    ///   its own: a second one with the same ID crashes.
    public init(restorationID: String?) {
        self.restorationID = restorationID
        super.init()
    }

    public func start(_ handler: @escaping @MainActor (WatchRadioEvent) -> Void) {
        guard central == nil else { return }
        self.handler = handler
        var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: false]
        #if os(iOS)
        if let restorationID { options[CBCentralManagerOptionRestoreIdentifierKey] = restorationID }
        #endif
        central = CBCentralManager(delegate: self, queue: .main, options: options)
    }

    public func watches() -> [FoundWatch] {
        guard let central, central.state == .poweredOn else { return [] }
        return central.retrieveConnectedPeripherals(withServices: [Self.service])
            .map { FoundWatch(id: $0.identifier, name: $0.name) }
    }

    public func use(_ id: UUID?) {
        wanted = id
        if let peripheral, peripheral.identifier != id { letGo(peripheral) }
        connect()
    }

    public func send(_ frame: Data) -> Bool {
        // Without a connection the frame is lost, which the link copes with; there's nothing to wait for.
        guard isListening, let peripheral, let writeTo else { return true }
        guard peripheral.canSendWriteWithoutResponse else { return false }
        peripheral.writeValue(frame, for: writeTo, type: .withoutResponse)
        return true
    }

    private func connect() {
        guard let central, central.state == .poweredOn, let wanted else { return }
        if peripheral == nil {
            peripheral =
                central.retrievePeripherals(withIdentifiers: [wanted]).first
                ?? central.retrieveConnectedPeripherals(withServices: [Self.service])
                .first { $0.identifier == wanted }
        }
        guard let peripheral else { return retry(after: Self.lookAgainSeconds) }
        peripheral.delegate = self
        if peripheral.state == .connected {
            peripheral.discoverServices([Self.service])
        } else {
            central.connect(peripheral)
        }
    }

    private func letGo(_ old: CBPeripheral) {
        dropped()
        old.delegate = nil
        peripheral = nil
        // Ends only this app's use of it: Pebble's app keeps its own.
        if central?.state == .poweredOn { central?.cancelPeripheralConnection(old) }
    }

    private func dropped() {
        writeTo = nil
        guard isListening else { return }
        isListening = false
        handler?(.disconnected)
    }
}

// The central runs on the main queue, so its callbacks come on the main actor.
extension BluetoothRadio: @preconcurrency CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            handler?(.power(.on))
            connect()
        case .poweredOff, .resetting:
            // Handles from before are no longer valid.
            dropped()
            peripheral = nil
            handler?(.power(.off))
        case .unauthorized, .unsupported: handler?(.power(.notAllowed))
        default: handler?(.power(.unknown))
        }
    }

    #if os(iOS)
    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        // The delegate has to be set at once, or what started the app is lost.
        for one in restored where one.identifier == wanted {
            peripheral = one
            one.delegate = self
        }
    }
    #endif

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        peripheral.discoverServices([Self.service])
    }

    public func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?
    ) {
        if peripheral === self.peripheral { retry(after: Self.retrySeconds) }
    }

    public func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?
    ) {
        guard peripheral === self.peripheral else { return }
        dropped()
        // Waits for the watch to come back, for as long as it takes.
        connect()
    }

    private func retry(after seconds: Double) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, !self.isListening else { return }
            self.connect()
        }
    }
}

extension BluetoothRadio: @preconcurrency CBPeripheralDelegate {
    private func unusable(failed: Bool) {
        dropped()
        handler?(.noService)
        if failed { retry(after: Self.retrySeconds) }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard peripheral === self.peripheral else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            // Without an error the watch really has none, and didModifyServices tells if that changes.
            unusable(failed: error != nil)
            return
        }
        peripheral.discoverCharacteristics([Self.toPhone, Self.toWatch], for: service)
    }

    public func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?
    ) {
        guard peripheral === self.peripheral else { return }
        guard let listen = service.characteristics?.first(where: { $0.uuid == Self.toPhone }),
            let write = service.characteristics?.first(where: { $0.uuid == Self.toWatch })
        else {
            unusable(failed: true)
            return
        }
        writeTo = write
        peripheral.setNotifyValue(true, for: listen)
    }

    public func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        guard peripheral === self.peripheral, characteristic.uuid == Self.toPhone else { return }
        guard error == nil, characteristic.isNotifying else {
            unusable(failed: true)
            return
        }
        isListening = true
        handler?(.connected(maxFrame: peripheral.maximumWriteValueLength(for: .withoutResponse)))
    }

    public func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        guard peripheral === self.peripheral, characteristic.uuid == Self.toPhone, error == nil,
            let value = characteristic.value
        else { return }
        handler?(.received(value))
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if peripheral === self.peripheral { handler?(.ready) }
    }

    /// The watch's firmware changed, for one.
    public func peripheral(_ peripheral: CBPeripheral, didModifyServices gone: [CBService]) {
        guard peripheral === self.peripheral, gone.contains(where: { $0.uuid == Self.service }) else { return }
        dropped()
        peripheral.discoverServices([Self.service])
    }
}
