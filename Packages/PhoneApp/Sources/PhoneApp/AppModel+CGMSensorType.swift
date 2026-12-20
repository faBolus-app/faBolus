import Foundation
import faBolusCore

/// How a sensor type change went, in faBolus's words, and where the screen goes next.
public struct CGMSensorTypeResult: Sendable, Hashable {
    public let succeeded: Bool
    /// A title when the screen shows the result as an alert rather than a line.
    public let title: String?
    public let message: String
    /// Where the screen goes once the pump has taken it; `nil` when it hasn't.
    public let next: CGMSensorTypeNext?
}

// MARK: - The pump's sensor type, and pairing a running G7 again

extension AppModel {
    /// The sensor types offered, as Tandem's Mobi app offers a card for each its pump's Dexcom feature bits
    /// name: none until that read comes back whole.
    public var cgmSensorChoices: [CGMSensorChoice] { pumpDexcomSensorChoices ?? [] }

    /// Reads what the sensor type screens offer from the pump: its Dexcom feature set. Never a t:slim.
    public func refreshPumpSensorOptions() async {
        guard managesPumpCGM, pump.link == .connected else {
            pumpDexcomSensorChoices = nil
            return
        }
        pumpDexcomSensorChoices = await session.readDexcomSensorChoices()
    }

    /// The sensor type may be changed, as Tandem's Mobi app opens Select Sensor: a pump whose sensor is managed
    /// from the phone, connected, no bolus going and no other Dexcom write out, and a recent read saying no
    /// session runs. A pending start counts as running, and a state not read or unknown offers nothing. Never a
    /// t:slim.
    public var canChangeCGMSensorType: Bool { dexcomWriteMayGo && pumpCGMSession == false }

    /// Sets the pump's sensor type, sent at once on a tap as Tandem's Mobi app sends it. The words and where the
    /// screen goes come from the pump's answer and the CGM status read after it, never from the app's mirrored
    /// pump state, which can lag that read.
    public func setCGMSensorType(_ choice: CGMSensorChoice) async -> CGMSensorTypeResult {
        guard canChangeCGMSensorType,
            AccessPolicy.evaluate(.manageCGMSession, surface: .phoneUI, context: access).allowed
        else {
            return CGMSensorTypeResult(
                succeeded: false, title: CGMSensorTypeCopy.notChangedTitle,
                message: pumpCGMSessionRunning
                    ? CGMSensorTypeCopy.notChanged(.sessionRunning) : CGMSensorTypeCopy.notSentBusy,
                next: nil)
        }
        // Held as the other Dexcom writes are, so none of them is offered while this one is out.
        dexcomWriteUnderWay = true
        let change = await session.setCGMSensorType(choice)
        dexcomWriteUnderWay = false
        return Self.cgmSensorTypeResult(choice, change)
    }

    /// The words for each way a sensor type write can end.
    static func cgmSensorTypeResult(_ choice: CGMSensorChoice, _ change: CGMSensorTypeChange) -> CGMSensorTypeResult {
        switch change.outcome {
        case .accepted:
            // Taken only with the read after it in (the session checks it names the type asked for).
            guard let after = change.after else {
                return CGMSensorTypeResult(
                    succeeded: false, title: nil, message: CGMSensorTypeCopy.unconfirmed, next: nil)
            }
            let next = CGMSensorTypeNext.after(choice, sessionRunning: after.sessionRunning)
            return CGMSensorTypeResult(
                succeeded: true, title: nil, message: CGMSensorTypeCopy.taken(after.sensor), next: next)
        case .unconfirmed:
            return CGMSensorTypeResult(
                succeeded: false, title: nil, message: CGMSensorTypeCopy.unconfirmed, next: nil)
        case .notSent:
            // Nothing went: TandemKit wouldn't build it, or the session held it back.
            return CGMSensorTypeResult(
                succeeded: false, title: CGMSensorTypeCopy.notChangedTitle,
                message: change.notBuilt ? CGMSensorTypeCopy.notSentChoice : CGMSensorTypeCopy.notSentBusy,
                next: nil)
        case .refused:
            return CGMSensorTypeResult(
                succeeded: false, title: CGMSensorTypeCopy.notChangedTitle,
                message: CGMSensorTypeCopy.notChanged(change.refusal), next: nil)
        }
    }

    /// A running G7 may be paired again from its own entry, as Tandem's Mobi app offers: connected, the pump's
    /// sensor a G7, and its session running. The write is the G7 pairing itself (`joinG7`).
    public var canRejoinG7: Bool {
        managesPumpCGM && pump.link == .connected && pumpCGMSensor == .g7 && pumpCGMSessionRunning
    }

    /// Pairs the running G7 again with its code, entered twice: the same write and words as pairing it.
    public func rejoinG7(code: String, verify: String) async -> DexcomResult {
        guard canRejoinG7 else {
            return DexcomResult(succeeded: false, title: DexcomCopy.g7NotStartedTitle, message: DexcomCopy.g7NotStarted)
        }
        return await joinG7(code: code, verify: verify)
    }
}
