import Alerts
import Foundation
import faBolusCore

// MARK: - A pump with no screen: its fixed pairing code and the recall check

extension AppModel {
    /// The dashboard shows the pump's own state in a card: a paired pump whose display is the phone. Asked of
    /// the controls, not of `hasOwnScreen`, which is false too for a pump not identified yet: a paired t:slim
    /// right after launch, before its model is read back, mustn't flash the card.
    public var showsPumpStateCard: Bool { pairing != nil && display.capabilities.controls == .phoneIsDisplay }

    /// The pairing code the user saved for a pump whose code doesn't change, to fill in when pairing again.
    public var savedPairingCode: String? { environment.pairingSecrets.savedCode }

    /// Saves the pump's fixed pairing code on this phone, or removes it with `nil`. Only offered where the
    /// capabilities say the code is fixed (`hasReusablePairingCode`).
    public func savePairingCode(_ code: String?) {
        do { try environment.pairingSecrets.saveCode(code) } catch {
            appLog.error("pairing code not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// The paired pump is on the FDA's recall list for its model and the user hasn't yet chosen to go on with
    /// it: shown as a warning until they do. The serial is the one the pairing trusts, so the check runs as
    /// soon as the first connection reports it.
    public var recallWarning: RecallWarning? {
        guard let pairing, let serial = pairing.trustedSerial,
            RecalledPumps.isRecalled(serial: serial, capabilities: pairing.model.capabilities),
            recallAcknowledgedSerial != serial
        else { return nil }
        return RecallWarning(model: pairing.model, serial: serial)
    }

    /// The user read the recall warning and goes on with the pump (owner decision: warn, and let them).
    public func acknowledgeRecall() {
        guard let serial = pairing?.trustedSerial else { return }
        recallAcknowledgedSerial = serial
    }

    private static let recallAcknowledgedKey = "recallAcknowledgedSerial"

    /// Observed through `recallAcknowledgement`, which the views read.
    var recallAcknowledgedSerial: UInt32? {
        get {
            _ = recallAcknowledgement
            return (environment.settingsDefaults.object(forKey: Self.recallAcknowledgedKey) as? Int).map {
                UInt32(truncatingIfNeeded: $0)
            }
        }
        set {
            environment.settingsDefaults.set(newValue.map { Int($0) }, forKey: Self.recallAcknowledgedKey)
            recallAcknowledgement += 1
        }
    }
}

// MARK: - A malfunction on a pump with no screen

extension AppModel {
    /// The malfunction to show full screen: a real malfunction (the pump's twins are already left out) on a
    /// pump whose display is the phone, until the user closes its message. It comes back on the next launch
    /// while the pump still reports it: a malfunction stops the pump for good. A pump with its own screen
    /// shows its malfunction there, and the app keeps it in the Alerts tab.
    public var malfunctionScreen: PumpAlert? {
        guard display.capabilities.controls == .phoneIsDisplay else { return nil }
        return (display.alerts?.value ?? []).first {
            $0.isMalfunction && !closedMalfunctionScreens.contains(Self.malfunctionScreenKey($0))
        }
    }

    /// The user closed the malfunction's message: its alarm stops repeating and sounding, and it stays in the
    /// Alerts tab while the pump reports it. Nothing is sent to the pump: the acknowledgement faBolus can send
    /// names no malfunction.
    public func closeMalfunctionScreen(_ alert: PumpAlert) async {
        closedMalfunctionScreens.insert(Self.malfunctionScreenKey(alert))
        await alerts.acknowledge(AlertEngine.pumpAlertIdentifier(alert))
    }

    private static func malfunctionScreenKey(_ alert: PumpAlert) -> String { AlertEngine.pumpAlertIdentifier(alert) }
}

/// A paired pump the FDA recalled.
public struct RecallWarning: Sendable, Hashable {
    public let model: PumpModel
    public let serial: UInt32

    public var title: String { "This \(model.displayName) is on an FDA recall" }

    public var message: String {
        "Pump serial \(serial) is on the FDA's Class 1 recall list for the Tandem \(model.displayName). Contact Tandem "
            + "Diabetes Care (\(PumpMalfunctionCopy.supportPhone)) about replacing it. You can keep using faBolus "
            + "with it meanwhile."
    }

    public var url: URL { RecalledPumps.recallURL }
}
