import Foundation

/// Why the link to the pump went down.
public enum PumpDisconnectReason: Sendable, Hashable, Codable {
    /// The user or the app asked to disconnect.
    case requested
    /// Bluetooth is off, unauthorized or resetting.
    case bluetoothUnavailable
    /// The link dropped. `code` is CoreBluetooth's error code when it gave one.
    case linkLost(code: Int?)
    /// Authentication failed or was rejected.
    case authenticationFailed
    /// The pump dropped the link right after rejecting a request it doesn't support. Expected after a
    /// probe, so it isn't counted as instability.
    case afterUnsupportedRequest(opcode: Int)
}

/// Why the link stopped trying to reach the pump on its own. Each needs the user: dropping alone never
/// stops reconnecting.
public enum PumpLinkFailure: Sendable, Hashable, Codable {
    /// The pump rejected the pairing code.
    case pairingRejected
    /// The pump's Bluetooth name names a model this release doesn't connect to.
    case unsupportedModel(PumpModel)
    /// The pump's Bluetooth name contradicts the model stored with the pairing.
    case identityMismatch
    /// A pairing scan found no pump in time.
    case pumpNotFound
    /// The pump closed the link twice while pairing: the code may be wrong, or the pump not on Pair Device.
    case pairingDropped
    /// The model number the pump reported isn't its model's (the one its name or the pairing gives).
    case modelNumberMismatch(PumpModel)
    /// The pump's API version (`nil` when it reported none) is outside the versions faBolus connects to
    /// for its model.
    case unsupportedAPI(PumpModel, PumpAPIVersion?)
    /// The pairing code's kind isn't one the model pairs with: a 16-character code for a Mobi.
    case pairingSchemeNotAllowed(PumpModel)
}

/// The typed event stream `PumpSession` emits. Consumers react to events rather than diffing state:
/// each event says what happened, and `readingsChanged` names the readings that changed and carries the
/// new state for anyone who shows it.
public enum PumpEvent: Sendable, Hashable {
    /// The link changed.
    case linkChanged(PumpLinkState)
    /// The link went down, and why.
    case disconnected(PumpDisconnectReason)
    /// The link keeps dropping before it holds, and reconnecting has backed off.
    case connectionUnstable
    /// The link held after being unstable.
    case connectionRestored
    /// The pump identified itself.
    case identified(PumpModel)
    /// These readings were updated; the state is the whole state after the update.
    case readingsChanged(Set<PumpState.Reading>, PumpState)
    /// The pump's open notifications changed.
    case alertsChanged([PumpAlert])
    /// The result of dismissing one of the pump's notifications.
    case alertDismissed(PumpAlert, DismissOutcome)
    /// faBolus set the pump's clock to the phone's local time, and this is what moved.
    case pumpClockSet(PumpClockChange)
    /// The pump reported how a cartridge change or fill is going.
    case cartridgeProgress(CartridgeProgress)
    /// A bolus request's outcome moved. The ledger records it before this is emitted.
    case bolusOutcome(RemoteBolusLedger.Key, BolusOutcome)
    /// Outcomes the ledger couldn't save before are saved now, so they no longer block a new bolus.
    case bolusOutcomesSaved
    /// The pump came from the watch, or its records have been read since: whether a bolus may start changed.
    case bolusBlockChanged
    /// An extended bolus's now part ended and only its later part runs, so a bolus all now may start alongside
    /// it. The ledger records it (`RemoteBolusLedger.markLaterPart`) before this is emitted.
    case bolusLaterPart(RemoteBolusLedger.Key)
    /// A pairing scan found a pump, or its signal moved. `model` is from its advertised name; `rssi` is in
    /// dBm (127 when unknown); `pairingStep` is the step a Mobi advertises, when the link passes it on.
    case pumpFound(peripheralID: UUID, name: String?, model: PumpModel, rssi: Int, pairingStep: PumpPairingStep? = nil)
    /// The link stopped trying on its own.
    case linkFailed(PumpLinkFailure)
    /// The pump's pairing went from this phone to a watch or back, or both say they have one.
    case pumpHolderChanged
    /// Pump history sync moved.
    case historySync(HistorySyncState)
}
