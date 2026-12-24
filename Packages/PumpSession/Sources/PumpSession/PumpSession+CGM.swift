import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// The Dexcom sensor is managed from the phone on this pump: a pump with no screen of its own. A t:slim
    /// gets none of these writes.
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

    /// Whether a session counts as running for the writes sent only without one: an active session does, and one
    /// whose start is pending; one stopped or stopping doesn't. A G7's grace period has no case of its own and
    /// runs within the session, so the old sensor is stopped before a new one is started or paired. An unknown
    /// state is nil: nothing goes.
    static func sessionRuns(_ state: CGMSessionState) -> Bool? {
        switch state {
        case .active, .startPending: true
        case .stopped, .stopPending: false
        case .unknown: nil
        }
    }

    /// Runs a write that goes only with no sensor session running, after reading, now, that
    /// none runs: what a Mobi does with one sent during a session is unknown. Nothing is sent when the read
    /// doesn't come back saying so.
    private func withNoSessionRunning(_ write: () async -> PumpWriteOutcome) async -> PumpWriteOutcome {
        guard await readCGMSessionRunning() == false, cgmWriteMayGo else { return .notSent }
        return await write()
    }

    /// Sets the G6 transmitter ID (SetG6TransmitterId). An ID that isn't one
    /// (`DexcomSensorEntry.isTransmitterID`) is never sent.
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

    /// Starts a G6 sensor session with its 4-digit code, or 0 for none (StartDexcomG6SensorSession).
    public func startG6Session(sensorCode: Int) async -> PumpWriteOutcome {
        guard cgmWriteMayGo, (0...9999).contains(sensorCode),
            let request = built(StartDexcomG6SensorSessionRequest(sensorCode: sensorCode), "StartDexcomG6SensorSession")
        else { return .notSent }
        return await cgmSessionWrite(request, needsNoSession: true) {
            ($0 as? StartDexcomG6SensorSessionResponse)?.status
        }
    }

    /// Pairs a G7 with its 4-digit code (SetDexcomG7PairingCode). Taken only when the reply's status is 0 and
    /// its pairing status says it succeeded: every other pairing status is taken as a session that didn't
    /// start.
    public func joinG7(pairingCode: String) async -> PumpWriteOutcome {
        guard cgmWriteMayGo, DexcomSensorEntry.isG7PairingCode(pairingCode), let code = Int(pairingCode),
            let request = built(SetDexcomG7PairingCodeRequest(pairingCode: code), "SetDexcomG7PairingCode")
        else { return .notSent }
        return await cgmSessionWrite(request, needsNoSession: true) {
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

    /// Sets the sensor type (SetSensorType: 1 G6, 3 G7). It counts as taken only when the reply's status and its
    /// acknowledgement (byte 1) are both 0, and the CGM status read after it names the type asked for; byte 1's
    /// code comes back as the refusal. That read is returned with the result, so the words come from what the pump
    /// reports rather than what was asked.
    public func setCGMSensorType(_ choice: CGMSensorChoice) async -> CGMSensorTypeChange {
        // The pump's CGM feeds Control-IQ, so, as for the other Dexcom writes, nothing goes while a bolus is under
        // way or being prepared (`cgmWriteMayGo`), nor beside another Dexcom write, whose read after it this one
        // would race. Nor unless a read made now says no session runs, a pending start counting as running and an
        // unknown state as not known: what a Mobi does with this write during a session is unknown.
        guard cgmWriteMayGo else { return CGMSensorTypeChange(outcome: .notSent) }
        guard let request = built(Self.sensorTypeRequest(choice), "SetSensorType") else {
            return CGMSensorTypeChange(outcome: .notSent, notBuilt: true)
        }
        var acknowledgement: Int?
        var after: CGMSensorReadBack?
        var outcome = await oneAtATime(.cgm) {
            let outcome = await withNoSessionRunning {
                await signedWrite(request) { message in
                    guard let reply = message as? SetSensorTypeResponse else { return nil }
                    // A short reply says nothing about byte 1; TandemKit reads it as status 1, refused.
                    if reply.cargo.count >= SetSensorTypeResponse.props.size {
                        acknowledgement = reply.statusAcknowledgement
                    }
                    return reply.accepted ? 0 : max(reply.status, 1)
                }
            }
            // Read within the write's turn, so no other Dexcom write comes between the write and what it did.
            if outcome != .notSent { after = await readCGMSensorNow() }
            return outcome
        }
        guard outcome != .notSent else {
            // The read made just before the write found a session running: said as that, not as one of many reasons.
            let running = cgmWriteMayGo && state.cgmSessionRunning?.value == true
            return CGMSensorTypeChange(outcome: .notSent, refusal: running ? .sessionRunning : nil)
        }
        // A type the pump took counts only once the read after it names that type.
        if outcome == .accepted, after?.sensor != PumpCGMSession.Sensor(id: choice.rawValue) {
            outcome = .unconfirmed
        }
        let refusal = outcome == .refused ? acknowledgement.flatMap { CGMSensorTypeRefusal(code: $0) } : nil
        return CGMSensorTypeChange(outcome: outcome, refusal: refusal, after: after)
    }

    /// The G7 pairing code the pump holds, from its CGM info read (GetG6TransmitterHardwareInfo, op 196), read to
    /// offer pairing that G7 again. No Mobi reply is on record, and on a t:slim with no sensor the read drew
    /// op-77 and a dropped link, so it goes only on a pump whose sensor is managed from the phone and only when
    /// asked for, as an untested read. Anything but a whole reply carrying a valid G7 pairing code counts as no
    /// code held. Never beside a bolus or a dose being prepared, held back when its turn comes too: the read once
    /// drew a dropped link, which mid-bolus would leave the bolus's outcome unknown.
    public func readStoredG7PairingCode() async -> String? {
        guard cgmWriteMayGo else { return nil }
        guard
            case .reply(let reply) = await exchange(
                GetG6TransmitterHardwareInfoRequest(), priority: .user, notDuringBolus: true),
            let m = reply.message as? GetG6TransmitterHardwareInfoResponse,
            m.cargo.count >= GetG6TransmitterHardwareInfoResponse.props.size
        else { return nil }
        let code = m.transmitterPairingCode.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return DexcomSensorEntry.isG7PairingCode(code) ? code : nil
    }

    /// Pairs the G7 again with the code the pump holds, never a typed one. The code is read again just before,
    /// and nothing goes unless it is still the one the user was shown; the pairing itself goes only with no
    /// session running (`joinG7`).
    public func rejoinG7(shownCode: String) async -> PumpWriteOutcome {
        guard cgmWriteMayGo, let code = await readStoredG7PairingCode(), code == shownCode else { return .notSent }
        return await joinG7(pairingCode: code)
    }

    /// The sensor types the pump's Dexcom feature set offers. Nil when the reply doesn't come back whole, with
    /// status 0, about that set: no card is offered then.
    public func readDexcomSensorChoices() async -> [CGMSensorChoice]? {
        guard managesCGMSession else { return nil }
        let read = PumpFeaturesV2Request(input: DexcomFeatureSet.index)
        guard case .reply(let reply) = await exchange(read, priority: .user),
            let m = reply.message as? PumpFeaturesV2Response,
            m.cargo.count >= PumpFeaturesV2Response.props.size, m.status == 0
        else { return nil }
        return DexcomFeatureSet.choices(replyIndex: m.supportedFeatureIndexId, bitmask: m.pumpFeaturesBitmask)
    }

    /// The sensor type write, or nil when TandemKit won't build it: a type past its byte.
    static func sensorTypeRequest(_ choice: CGMSensorChoice) -> SetSensorTypeRequest? {
        SetSensorTypeRequest(cgmSensorType: choice.rawValue)
    }

    /// The read after a sensor type write: the CGM status, which names the sensor type and the
    /// session's state (running as `sessionRuns` counts it), in the form this pump reads, published as any other
    /// read's is. Nil when the reply doesn't come back whole, or comes in a form that doesn't name the type.
    private func readCGMSensorNow() async -> CGMSensorReadBack? {
        let read = onThisPump(CGMStatusRequest(), now: uptime())
        guard case .reply(let reply) = await readBack(read) else { return nil }
        switch reply.message {
        case let m as CGMStatusCResponse where m.cargo.count >= CGMStatusCResponse.props.size:
            return CGMSensorReadBack(
                sensor: PumpCGMSession.Sensor(id: m.cgmSensorTypeId),
                sessionRunning: Self.sessionRuns(m.sessionState))
        case let m as CgmStatusV2Response where m.cargo.count >= CgmStatusV2Response.props.size:
            return CGMSensorReadBack(
                sensor: PumpCGMSession.Sensor(id: m.cgmSensorTypeId),
                sessionRunning: Self.sessionRuns(m.sessionState))
        default:
            return nil
        }
    }

    /// Sends a fingerstick to the pump's Dexcom as a calibration (RemoteBgEntry with its calibrate flag on), under
    /// the `.settings` grant TandemKit asks of a calibration. Taken on the reply's status, the only field it has; a
    /// short or empty reply never counts as taken. The CGM status is read after it whatever the answer, and its times
    /// returned with the result, so the words come from what the pump reports.
    public func calibrateCGM(mgdl: Int) async -> CGMCalibrationWrite {
        // A calibration shifts every later reading Control-IQ and the bolus calculator dose from, so, as for the
        // writes that change how the pump doses, nothing goes while a bolus is under way or being prepared
        // (`cgmWriteMayGo`, checked again when its turn comes), nor beside another Dexcom write, whose read after
        // it this one would race. Nor unless a CGM status read made now says a session runs (a pending start counts as
        // running, as `sessionRuns` has it) and its sensor is out of warm-up; a state not known sends nothing.
        guard cgmWriteMayGo, CGMCalibration.isValid(mgdl: mgdl), calibrationIsOffered else {
            return CGMCalibrationWrite(outcome: .notSent)
        }
        var after: PumpCGMSessionTimes?
        let outcome = await oneAtATime(.cgm) {
            guard await readCGMSessionRunning() == true, cgmWriteMayGo, calibrationIsOffered else { return .notSent }
            let outcome = await signedWrite(stampedWith: { Self.calibrationRequest(mgdl: mgdl, uptime: $0) }) {
                ($0 as? RemoteBgEntryResponse)?.status
            }
            // Read within the write's turn, so no other Dexcom write comes between the write and what it did.
            if outcome != .notSent { after = await readCGMSessionTimesNow() }
            return outcome
        }
        guard outcome != .notSent else { return CGMCalibrationWrite(outcome: .notSent) }
        return CGMCalibrationWrite(outcome: outcome, after: after)
    }

    /// A calibration is offered by the CGM status as last read.
    private var calibrationIsOffered: Bool {
        CGMCalibration.isOffered(
            connected: state.link.isConnected, sessionRunning: state.cgmSessionRunning?.value,
            sessionActive: state.cgmSessionActive?.value, session: state.cgmSession,
            sensorStarted: state.cgmSessionTimes?.value.sensorStarted, lastReading: state.glucose?.measuredAt,
            now: clock())
    }

    /// The calibration: the BG entry a bolus sends, with the calibrate flag on and no bolus named. Nil when TandemKit
    /// won't build it, and then nothing is sent.
    static func calibrationRequest(mgdl: Int, uptime: UInt32) -> RemoteBgEntryRequest? {
        BolusCommands.bgEntry(mgdl: mgdl, uptime: uptime, bolusId: 0, calibrating: true)
    }

    /// The CGM status read now, in the form this pump reads, for when it says the sensor started and was last
    /// calibrated; published as any other read's is. Nil when the reply doesn't come back whole.
    private func readCGMSessionTimesNow() async -> PumpCGMSessionTimes? {
        let read = onThisPump(CGMStatusRequest(), now: uptime())
        guard case .reply(let reply) = await readBack(read) else { return nil }
        let context = PumpReadings.Context(receivedAt: clock(), anchor: anchor)
        switch reply.message {
        case let m as CGMStatusCResponse where m.cargo.count >= CGMStatusCResponse.props.size:
            return PumpReadings.sessionTimes(m.sensorStartedTimestamp, m.lastCalibrationTimestamp, context)
        case let m as CgmStatusV2Response where m.cargo.count >= CgmStatusV2Response.props.size:
            return PumpReadings.sessionTimes(m.sensorStartedTimestamp, m.lastCalibrationTimestamp, context)
        case let m as CGMStatusResponse where m.cargo.count >= CGMStatusResponse.props.size:
            return PumpReadings.sessionTimes(m.sensorStartedTimestamp, m.lastCalibrationTimestamp, context)
        default:
            return nil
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
