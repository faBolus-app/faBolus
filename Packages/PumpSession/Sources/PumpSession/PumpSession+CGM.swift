import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// The Dexcom sensor is managed from the phone on this pump: a pump with no screen of its own, as Tandem's
    /// Mobi app manages it. A t:slim gets none of these writes.
    var managesCGMSession: Bool {
        connectionCapabilities?.managementActions.contains(.cgmSession) == true && state.link.isConnected
    }

    /// Sets the G6 transmitter ID (SetG6TransmitterId), as Tandem's Mobi app does once the ID is entered twice.
    /// An ID that isn't one (`DexcomSensorEntry.isTransmitterID`) is never sent.
    public func setG6TransmitterID(_ id: String) async -> PumpWriteOutcome {
        let id = id.uppercased()
        guard managesCGMSession, DexcomSensorEntry.isTransmitterID(id) else { return .notSent }
        let outcome = await signedWrite(SetG6TransmitterIdRequest(txId: id)) {
            ($0 as? SetG6TransmitterIdResponse)?.status
        }
        // The transmitter string is read again, whatever the answer: it says what the pump holds.
        onceThisConnection.remove(.cgmHardware)
        due[.settings] = uptime()
        return outcome
    }

    /// Starts a G6 sensor session with its 4-digit code, or 0 for none (StartDexcomG6SensorSession), as Tandem's
    /// Mobi app's Start does.
    public func startG6Session(sensorCode: Int) async -> PumpWriteOutcome {
        guard managesCGMSession, (0...9999).contains(sensorCode) else { return .notSent }
        return await cgmSessionWrite(StartDexcomG6SensorSessionRequest(sensorCode: sensorCode)) {
            ($0 as? StartDexcomG6SensorSessionResponse)?.status
        }
    }

    /// Pairs a G7 with its 4-digit code (SetDexcomG7PairingCode, Tandem's JoinG7). Taken only when the reply's
    /// status is 0 and its pairing status says it succeeded: Tandem's Mobi app shows "Sensor Session Not
    /// Started" for every other pairing status.
    public func joinG7(pairingCode: String) async -> PumpWriteOutcome {
        guard managesCGMSession, DexcomSensorEntry.isG7PairingCode(pairingCode), let code = Int(pairingCode) else {
            return .notSent
        }
        return await cgmSessionWrite(SetDexcomG7PairingCodeRequest(pairingCode: code)) {
            guard let reply = $0 as? SetDexcomG7PairingCodeResponse else { return nil }
            return reply.status == 0 && reply.pairingStatus == .success ? 0 : max(reply.status, 1)
        }
    }

    /// Stops the sensor session (StopDexcomCGMSensorSession), which can't be restarted.
    public func stopCGMSession() async -> PumpWriteOutcome {
        guard managesCGMSession else { return .notSent }
        return await cgmSessionWrite(StopDexcomCGMSensorSessionRequest()) {
            ($0 as? StopDexcomCGMSensorSessionResponse)?.status
        }
    }

    /// A session write, then the CGM status read again, whatever the answer: it says what the pump did.
    private func cgmSessionWrite(
        _ request: any TandemMessages.Message, status: (any TandemMessages.Message) -> Int?
    ) async -> PumpWriteOutcome {
        let outcome = await signedWrite(request, status: status)
        due[.settings] = uptime()
        return outcome
    }
}
