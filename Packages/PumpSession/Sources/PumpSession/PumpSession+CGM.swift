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

    /// A Dexcom write may be asked for: the sensor is managed from the phone, and no bolus is being prepared or
    /// goes, an extended bolus's later part included. Checked again when the write's turn comes (`signedWrite`):
    /// each is an untested write, which waits while a bolus is followed, and it would act hours after the press.
    var cgmWriteMayGo: Bool { managesCGMSession && !bolusUnderway && preparingDose == 0 }

    /// Reads, now, whether the pump runs a sensor session: nil unless the read came back saying.
    func readCGMSessionRunning() async -> Bool? {
        let read = onThisPump(CGMStatusRequest(), now: uptime())
        guard case .reply(let reply) = await exchange(read, priority: .user) else { return nil }
        switch reply.message {
        case let m as CGMStatusCResponse:
            return m.cargo.count >= CGMStatusCResponse.props.size ? Self.sessionRuns(m.sessionState) : nil
        case let m as CgmStatusV2Response:
            return m.cargo.count >= CgmStatusV2Response.props.size ? Self.sessionRuns(m.sessionState) : nil
        case let m as CGMStatusResponse: return Self.sessionRuns(m.sessionState)
        default: return nil
        }
    }

    /// Whether a session counts as running for the writes Tandem's Mobi app offers only without one: its Dexcom
    /// screen offers Stop for an active session and for one whose start is pending, and Start only for one
    /// stopped or stopping. It has no case of its own for a G7's grace period, which runs within the session, so
    /// the old sensor is stopped before a new one is started or paired. An unknown state is nil: nothing goes.
    static func sessionRuns(_ state: CGMSessionState) -> Bool? {
        switch state {
        case .active, .startPending: true
        case .stopped, .stopPending: false
        case .unknown: nil
        }
    }

    /// Runs a write that Tandem's Mobi app sends only with no sensor session running, after reading, now, that
    /// none runs: what a Mobi does with one sent during a session is unknown. Nothing is sent when the read
    /// doesn't come back saying so.
    private func withNoSessionRunning(_ write: () async -> PumpWriteOutcome) async -> PumpWriteOutcome {
        guard await readCGMSessionRunning() == false, cgmWriteMayGo else { return .notSent }
        return await write()
    }

    /// Sets the G6 transmitter ID (SetG6TransmitterId), as Tandem's Mobi app does once the ID is entered twice.
    /// An ID that isn't one (`DexcomSensorEntry.isTransmitterID`) is never sent.
    public func setG6TransmitterID(_ id: String) async -> PumpWriteOutcome {
        let id = id.uppercased()
        guard cgmWriteMayGo, DexcomSensorEntry.isTransmitterID(id) else { return .notSent }
        let outcome = await oneAtATime(.cgm) {
            await withNoSessionRunning {
                await signedWrite(SetG6TransmitterIdRequest(txId: id)) { ($0 as? SetG6TransmitterIdResponse)?.status }
            }
        }
        guard outcome != .notSent else { return .notSent }
        // The transmitter string is read again, whatever the answer: it says what the pump holds.
        onceThisConnection.remove(.cgmHardware)
        due[.settings] = uptime()
        return outcome
    }

    /// Starts a G6 sensor session with its 4-digit code, or 0 for none (StartDexcomG6SensorSession), as Tandem's
    /// Mobi app's Start does.
    public func startG6Session(sensorCode: Int) async -> PumpWriteOutcome {
        guard cgmWriteMayGo, (0...9999).contains(sensorCode) else { return .notSent }
        return await cgmSessionWrite(StartDexcomG6SensorSessionRequest(sensorCode: sensorCode), needsNoSession: true) {
            ($0 as? StartDexcomG6SensorSessionResponse)?.status
        }
    }

    /// Pairs a G7 with its 4-digit code (SetDexcomG7PairingCode, Tandem's JoinG7). Taken only when the reply's
    /// status is 0 and its pairing status says it succeeded: Tandem's Mobi app shows "Sensor Session Not
    /// Started" for every other pairing status.
    public func joinG7(pairingCode: String) async -> PumpWriteOutcome {
        guard cgmWriteMayGo, DexcomSensorEntry.isG7PairingCode(pairingCode), let code = Int(pairingCode) else {
            return .notSent
        }
        return await cgmSessionWrite(SetDexcomG7PairingCodeRequest(pairingCode: code), needsNoSession: true) {
            guard let reply = $0 as? SetDexcomG7PairingCodeResponse else { return nil }
            return reply.status == 0 && reply.pairingStatus == .success ? 0 : max(reply.status, 1)
        }
    }

    /// Stops the sensor session (StopDexcomCGMSensorSession), which can't be restarted.
    public func stopCGMSession() async -> PumpWriteOutcome {
        guard cgmWriteMayGo else { return .notSent }
        return await cgmSessionWrite(StopDexcomCGMSensorSessionRequest(), needsNoSession: false) {
            ($0 as? StopDexcomCGMSensorSessionResponse)?.status
        }
    }

    /// A session write, one at a time, then the CGM status read again whenever one went out, whatever the
    /// answer: it says what the pump did.
    private func cgmSessionWrite(
        _ request: any TandemMessages.Message, needsNoSession: Bool, status: (any TandemMessages.Message) -> Int?
    ) async -> PumpWriteOutcome {
        let outcome = await oneAtATime(.cgm) {
            if needsNoSession { return await withNoSessionRunning { await signedWrite(request, status: status) } }
            return await signedWrite(request, status: status)
        }
        if outcome != .notSent { due[.settings] = uptime() }
        return outcome
    }
}
