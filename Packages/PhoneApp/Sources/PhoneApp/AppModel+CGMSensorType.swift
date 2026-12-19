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
    /// name. Which bits those are isn't on record, so both are offered and the pump's own refusal (an invalid
    /// type, or no support package) says when it can't take one.
    public var cgmSensorChoices: [CGMSensorChoice] { CGMSensorChoice.allCases }

    /// The sensor type may be changed, as Tandem's Mobi app opens Select Sensor: a pump whose sensor is managed
    /// from the phone, connected, and no session running. Never a t:slim.
    public var canChangeCGMSensorType: Bool {
        managesPumpCGM && pump.link == .connected && pump.cgmSessionActive?.value == false
    }

    /// Sets the pump's sensor type, sent at once on a tap as Tandem's Mobi app sends it. What the screen shows
    /// afterwards is the sensor the pump reports, read again after the write.
    public func setCGMSensorType(_ choice: CGMSensorChoice) async -> CGMSensorTypeResult {
        guard canChangeCGMSensorType,
            AccessPolicy.evaluate(.manageCGMSession, surface: .phoneUI, context: access).allowed
        else {
            return CGMSensorTypeResult(
                succeeded: false, title: CGMSensorTypeCopy.notChangedTitle,
                message: CGMSensorTypeCopy.notChanged(nil), next: nil)
        }
        let change = await session.setCGMSensorType(choice)
        switch change.outcome {
        case .accepted:
            let next = CGMSensorTypeNext.after(choice, sessionRunning: pump.cgmSessionActive?.value)
            return CGMSensorTypeResult(
                succeeded: true, title: nil,
                message: next == .sessionUnknown ? CGMSensorTypeCopy.sessionUnknown : CGMSensorTypeCopy.taken,
                next: next)
        case .unconfirmed:
            return CGMSensorTypeResult(
                succeeded: false, title: nil, message: CGMSensorTypeCopy.unconfirmed, next: nil)
        case .refused, .notSent:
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
