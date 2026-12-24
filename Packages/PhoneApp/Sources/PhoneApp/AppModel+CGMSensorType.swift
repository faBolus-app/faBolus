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

// MARK: - The pump's sensor type, and Rejoin G7

extension AppModel {
    /// The sensor types offered, one for each the pump's Dexcom feature bits name: none until that read comes back
    /// whole.
    public var cgmSensorChoices: [CGMSensorChoice] { pumpDexcomSensorChoices ?? [] }

    /// Reads what the sensor type screens offer from the pump: its Dexcom feature set. Never a t:slim.
    public func refreshPumpSensorOptions() async {
        guard managesPumpCGM, pump.link == .connected else {
            pumpDexcomSensorChoices = nil
            return
        }
        let asked = pairing?.peripheralID
        let choices = await session.readDexcomSensorChoices()
        guard pairing?.peripheralID == asked else { return }
        pumpDexcomSensorChoices = choices
    }

    /// The sensor type may be changed: a pump whose sensor is managed from the phone, connected, no bolus going and
    /// no other Dexcom write out, and a recent read saying no session runs. A pending start counts as running, and a
    /// state not read or unknown offers nothing. Never a t:slim.
    public var canChangeCGMSensorType: Bool { dexcomWriteMayGo && pumpCGMSession == false }

    /// Sets the pump's sensor type, sent at once on a tap. The words and where the screen goes come from the pump's
    /// answer and the CGM status read after it, never from the app's mirrored pump state, which can lag that read.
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
        // As after another Dexcom write whose outcome isn't known: the buttons stay off until the status is read.
        if change.outcome == .unconfirmed { dexcomUnconfirmedAt = now }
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
            let message =
                change.notBuilt
                ? CGMSensorTypeCopy.notSentChoice
                : change.refusal.map(CGMSensorTypeCopy.notChanged) ?? CGMSensorTypeCopy.notSentBusy
            return CGMSensorTypeResult(
                succeeded: false, title: CGMSensorTypeCopy.notChangedTitle, message: message, next: nil)
        case .refused:
            return CGMSensorTypeResult(
                succeeded: false, title: CGMSensorTypeCopy.notChangedTitle,
                message: CGMSensorTypeCopy.notChanged(change.refusal), next: nil)
        }
    }

    /// Rejoin G7 is offered: the pump's sensor a G7, a recent read saying no session runs (a pending start counts as
    /// running, and an unknown state offers nothing), the pump holding a G7 pairing code, and a Dexcom write free to
    /// go.
    public var canRejoinG7: Bool {
        canStartPumpCGMSession && pumpCGMSensor == .g7 && pumpStoredG7PairingCode != nil
    }

    /// The G7 pairing code may be read now: a G7 with no session running could be paired again with it, and no
    /// bolus goes or is being made ready, beside which the untested read isn't sent. The screen reads again when
    /// this changes.
    public var storedG7CodeReadMayGo: Bool {
        managesPumpCGM && pump.link == .connected && pumpCGMSensor == .g7 && pumpCGMSession == false
            && !bolusGoingForManagement
    }

    /// Reads the G7 pairing code the pump holds, only while a G7 with no session running could be paired again
    /// with it: the read is untested on a Mobi, so it isn't sent when its answer couldn't be used, nor beside a
    /// bolus. Never a t:slim.
    public func refreshStoredG7PairingCode() async {
        guard storedG7CodeReadMayGo else {
            pumpStoredG7PairingCode = nil
            return
        }
        let asked = pairing?.peripheralID
        let code = await session.readStoredG7PairingCode()
        guard pairing?.peripheralID == asked else { return }
        pumpStoredG7PairingCode = code
    }

    /// Pairs the G7 again with the code the pump holds, the one the user was shown: the same write and words as
    /// pairing it. Nothing goes if the pump no longer holds that code when the write's turn comes.
    public func rejoinG7() async -> DexcomResult {
        guard canRejoinG7, let code = pumpStoredG7PairingCode else {
            if pumpCGMSessionRunning {
                return DexcomResult(succeeded: false, title: nil, message: DexcomCopy.sessionRunning)
            }
            return DexcomResult(succeeded: false, title: nil, message: CGMSensorTypeCopy.rejoinNotOffered)
        }
        let result = await dexcomWrite(
            done: DexcomCopy.g7Paired, refused: (DexcomCopy.g7NotStartedTitle, DexcomCopy.g7NotStarted)
        ) { await session.rejoinG7(shownCode: code) }
        // Not paired: the pump may hold another code now, or none, so what is offered next comes from a new read.
        if !result.succeeded { await refreshStoredG7PairingCode() }
        return result
    }
}
