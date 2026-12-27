#if DEBUG
import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// DEBUG builds only: how a developer write ended.
public enum DeveloperWriteOutcome: Sendable, Hashable {
    /// Refused before anything was sent.
    case refused(DeveloperWriteRefusal)
    /// Sent, and how the pump answered.
    case sent(PumpWriteOutcome)
}

/// DEBUG builds only: a delay the Debug menu puts on one request, by its name (`PumpSession.delayableRequests`).
/// The delay runs inside the request's own deadline, so a delay as long as the deadline makes the request time out.
public struct RequestDelay: Sendable, Hashable, Codable {
    public var request: String
    /// Seconds, or nil for the request's own deadline and one second more, so it always
    /// times out, to try what follows a request left unanswered.
    public var seconds: Double?

    public init(request: String, seconds: Double?) {
        self.request = request
        self.seconds = seconds
    }

    /// The requests that stop insulin, never delayed: a delay is kept across launches, and one forgotten on a
    /// cancel or a suspend would quietly keep it from going. A delay saved on one of them before does nothing.
    static let neverDelayed: Set<String> = [
        String(describing: CancelBolusRequest.self), String(describing: SuspendPumpingRequest.self),
        String(describing: StopTempRateRequest.self)
    ]

    /// How long to hold `message` back, nil for not at all: only the chosen request is held.
    func wait(before message: any TandemMessages.Message, deadline: Double) -> Double? {
        guard String(describing: type(of: message)) == request, !Self.neverDelayed.contains(request) else {
            return nil
        }
        guard let seconds else { return deadline + 1 }
        return seconds > 0 ? seconds : nil
    }
}

/// DEBUG builds only: one control message the session sent, and how it ended, for the Debug menu's log.
public struct ControlMessageLogEntry: Sendable, Hashable, Identifiable {
    public let id: Int
    public let at: Date
    public let request: String
    public let result: String
}

/// DEBUG builds only: the pump's identity and software as read on demand for the Debug menu.
public struct DebugPumpInfo: Sendable, Hashable {
    public var serialNumber: UInt32?
    public var partNumber: UInt32?
    public var armSoftwareVersion: UInt32?
    public var mspSoftwareVersion: UInt32?
    /// Each MCU's software, as op 143 answered for it.
    public var software: [Software] = []
    /// The Bluetooth SoftDevice's version, major.minor.bugfix.
    public var softDevice: String?
    /// The pump's clock as this was read, seconds since 2008-01-01 by its own wall clock, carried on from its last read.
    public var pumpClock: UInt32?

    public struct Software: Sendable, Hashable {
        /// The MCU type the reply names (byte 0 of a Mobi's).
        public let mcuType: Int
        public let appVersion: String
        public let appPartNumber: Int
        public let appRevision: Int
        public let bootloaderVersion: String
        public let bootloaderPartNumber: Int
        public let bootloaderRevision: Int
    }
}

/// DEBUG builds only: the pump's alarms as one AlarmStatus read gave them.
public struct DebugAlarmStatus: Sendable, Hashable {
    public let bitmap: UInt64
    /// Each set bit, with TandemKit's name for it where it has one.
    public let alarms: [Alarm]

    public struct Alarm: Sendable, Hashable {
        public let bit: Int
        public let name: String?
    }
}

extension PumpSession {
    /// The developer writes are this connection's: a Mobi, in a build and launch that turned them on.
    private var managesDeveloperWrites: Bool {
        connectionCapabilities?.managementActions.contains(.developerWrites) == true && state.link.isConnected
    }

    private var connectionAPIVersion: PumpAPIVersion? {
        identity?.apiVersion.map { PumpAPIVersion(major: $0.major, minor: $0.minor) }
    }

    /// The checks every developer write makes first: offered, at the pump's API floor, no bolus going or dose
    /// being prepared (an untested write would wait behind it for hours, and a factory reset or shelf mode must not
    /// land in the middle of one), and no other developer write out, whose answer this one would race.
    private func developerWriteRefusal(_ write: DeveloperWrite) -> DeveloperWriteRefusal? {
        guard managesDeveloperWrites else { return .notOffered }
        guard write.meetsMinimumAPI(connectionAPIVersion) else { return .pumpTooOld }
        if developerWriteUnderway { return .anotherWriteUnderway }
        return bolusUnderway || preparingDose > 0 ? .bolusUnderway : nil
    }

    /// Resets the pump to its factory state (FactoryResetB with its fixed key, the pump's serial and shelf mode
    /// off): only at API 3.3 or later and with insulin stopped, read fresh. `typedSerial` must be the connected
    /// pump's serial. The caller forgets the pump once it is taken.
    public func factoryReset(typedSerial: String) async -> DeveloperWriteOutcome {
        if let refusal = developerWriteRefusal(.factoryReset) { return .refused(refusal) }
        guard let serial = identity?.unit?.serialNumber,
            typedSerial.trimmingCharacters(in: .whitespaces) == String(serial)
        else { return .refused(.serialMismatch) }
        guard let request = Self.developerRequest(FactoryResetBRequest(serialNumber: serial), "FactoryResetB")
        else { return .refused(.notBuilt) }
        // Held as a resume and a cartridge step are, so none lands between the check that insulin is stopped and the
        // reset.
        guard writesUnderWay.insert(.therapy).inserted else { return .refused(.anotherWriteUnderway) }
        developerWriteUnderway = true
        defer {
            developerWriteUnderway = false
            writesUnderWay.remove(.therapy)
        }
        guard let status = await freshPumpStatus() else { return .refused(.checkNotRead) }
        if status.isDeliveringTherapy { return .refused(.insulinRunning) }
        // That read awaited the pump: a bolus started or a dose begun meanwhile holds the reset back too. So does
        // one only this app can settle, unsettled or in flight, as for unpairing (`bolusKeepsThePump`): the reset
        // erases the history that would settle it, and the pairing faBolus then couldn't forget. No bolus may
        // start from this check until the reset is answered.
        bolusHolds += 1
        defer { bolusHolds -= 1 }
        guard !bolusUnderway, preparingDose == 0, await !bolusKeepsThePump() else { return .refused(.bolusUnderway) }
        return .sent(await developerWrite(request, reply: FactoryResetBResponse.self))
    }

    /// Puts the pump into shelf mode (ActivateShelfMode): at API 3.0 or later, with no other check.
    public func activateShelfMode() async -> DeveloperWriteOutcome {
        if let refusal = developerWriteRefusal(.shelfMode) { return .refused(refusal) }
        guard let request = Self.developerRequest(ActivateShelfModeRequest(), "ActivateShelfMode") else {
            return .refused(.notBuilt)
        }
        developerWriteUnderway = true
        defer { developerWriteUnderway = false }
        return .sent(await developerWrite(request, reply: ActivateShelfModeResponse.self))
    }

    /// Sends a test-firmware request (TipsControlGenericTest), only when a fresh read of the pump's control features
    /// reports the test (`DeveloperTestRequest.featureBit`). A pump that doesn't report it, presumably any without
    /// test firmware, is sent nothing.
    public func sendTestRequest(_ test: DeveloperTestRequest) async -> DeveloperWriteOutcome {
        if let refusal = developerWriteRefusal(.testRequest) { return .refused(refusal) }
        guard let request = Self.developerRequest(Self.testRequest(test), "SendTipsControlGenericTest") else {
            return .refused(.notBuilt)
        }
        developerWriteUnderway = true
        defer { developerWriteUnderway = false }
        guard case .reply(let reply) = await exchange(PumpFeaturesV2Request(input: 2), priority: .user),
            let features = reply.message as? PumpFeaturesV2Response,
            features.cargo.count >= PumpFeaturesV2Response.props.size, features.supportedFeatureIndexId == 2
        else { return .refused(.checkNotRead) }
        guard features.pumpFeaturesBitmask & (1 << DeveloperTestRequest.featureBit) != 0 else {
            return .refused(.testFeatureOff)
        }
        guard !bolusUnderway, preparingDose == 0 else { return .refused(.bolusUnderway) }
        return .sent(await developerWrite(request, reply: SendTipsControlGenericTestResponse.self))
    }

    /// The test request with the user's six parameters.
    static func testRequest(_ test: DeveloperTestRequest) -> SendTipsControlGenericTestRequest {
        let p = test.parameters
        return SendTipsControlGenericTestRequest(
            param1: p[0], param2: p[1], param3: p[2], param4: p[3], param5: p[4], param6: p[5])
    }

    /// A developer write only in the form TandemKit sends one (the fixed key and shelf mode off for a reset; a
    /// test of type 1 to 4, a battery override at 0 to 101 percent), else nil: the same check the link makes, so a
    /// request it would refuse is refused here, with the reason, and never queued. faBolus checks every value
    /// first, so a nil means faBolus's form and TandemKit's disagree.
    static func developerRequest<Request: TandemMessages.Message>(
        _ request: Request, _ name: StaticString
    ) -> Request? {
        guard SupportMatrix.isAllowedSignedWrite(request, on: .mobi, allowingDeveloperWrites: true) else {
            sessionLog.error("\(String(describing: name), privacy: .public) not in TandemKit's form; not sent")
            return nil
        }
        return request
    }

    /// Sends a developer write and reads its reply as a status byte first (0 assumed to be the pump taking
    /// it; pumpX2 gives FactoryResetB and ActivateShelfMode no field at all). A reply with no status byte says
    /// nothing either way, so it counts as unconfirmed, never as taken. The cargo is read rather than TandemKit's
    /// field, since its test reply reads status 0 from an empty one.
    private func developerWrite(
        _ request: any TandemMessages.Message, reply: any ResponseMessage.Type
    ) async -> PumpWriteOutcome {
        var statusless = false
        let outcome = await signedWrite(request) { message in
            guard ObjectIdentifier(type(of: message)) == ObjectIdentifier(reply) else { return nil }
            guard let status = message.cargo.first else {
                statusless = true
                return nil
            }
            return Int(status)
        }
        return statusless && outcome == .refused ? .unconfirmed : outcome
    }

    /// Reads the pump's alarms once (AlarmStatus); nil when it doesn't answer. The reply also updates the alerts
    /// as any alarm read does.
    public func readAlarmStatus() async -> DebugAlarmStatus? {
        guard state.link.isConnected,
            case .reply(let reply) = await exchange(AlarmStatusRequest(), priority: .user),
            let alarms = reply.message as? AlarmStatusResponse, alarms.cargo.count >= AlarmStatusResponse.props.size
        else { return nil }
        let bits = (0..<64).filter { alarms.bitmap & (1 << UInt64($0)) != 0 }
        return DebugAlarmStatus(
            bitmap: alarms.bitmap,
            alarms: bits.map { DebugAlarmStatus.Alarm(bit: $0, name: AlarmStatusResponse.name(for: $0)?.title) })
    }

    /// The MCU types the software read asks about, as the connection's own read asks (ARM, BLE and MSP). Each reply
    /// names its own, and that is what is shown.
    static let softwareInfoMCUTypes = PumpSoftwareVersions.mcuTypes

    /// Reads the pump's version and, on a Mobi, each MCU's software and the Bluetooth SoftDevice's version. A read
    /// that doesn't come back leaves its rows empty. A t:slim is sent only PumpVersion, which its handshake reads
    /// already: the others have no record on it (BleSoftwareInfo drew an op-77 from one).
    public func readPumpInfo() async -> DebugPumpInfo {
        var info = DebugPumpInfo()
        info.pumpClock = anchor?.pumpTime(at: clock())
        guard state.link.isConnected else { return info }
        if case .reply(let reply) = await exchange(PumpVersionRequest(), priority: .user),
            let version = reply.message as? PumpVersionResponse, version.cargo.count >= PumpVersionResponse.props.size
        {
            info.serialNumber = version.serialNum
            info.partNumber = version.partNum
            info.armSoftwareVersion = version.armSwVer
            info.mspSoftwareVersion = version.mspSwVer
        }
        guard state.model == .mobi else { return info }
        for mcu in Self.softwareInfoMCUTypes {
            guard case .reply(let reply) = await exchange(CommonSoftwareInfoRequest(mcuType: mcu), priority: .user),
                let response = reply.message as? CommonSoftwareInfoResponse,
                case .mobi(let software)? = SoftwareInfoReply(response, model: .mobi)
            else { continue }
            info.software.append(
                DebugPumpInfo.Software(
                    mcuType: software.mcuType, appVersion: software.appSoftwareVersion,
                    appPartNumber: software.appSoftwarePartNumber, appRevision: software.appSoftwarePartRevisionNumber,
                    bootloaderVersion: software.bootloaderVersion, bootloaderPartNumber: software.bootloaderPartNumber,
                    bootloaderRevision: software.bootloaderPartRevisionNumber))
        }
        if case .reply(let reply) = await exchange(BleSoftwareInfoRequest(), priority: .user),
            let ble = reply.message as? BleSoftwareInfoResponse, ble.cargo.count >= BleSoftwareInfoResponse.props.size
        {
            info.softDevice =
                "\(ble.softDeviceMajorVersion).\(ble.softDeviceMinorVersion).\(ble.softDeviceBugfixVersion)"
        }
        return info
    }

    /// The requests the Debug menu can delay: every one the session sends, by name, but those that stop insulin
    /// (`RequestDelay.neverDelayed`).
    public static var delayableRequests: [String] {
        Array(Set(commandNames.values).subtracting(RequestDelay.neverDelayed)).sorted()
    }

    /// Sets or clears the Debug menu's delay on one request, from the next request sent.
    public func setRequestDelay(_ delay: RequestDelay?) {
        requestDelay = delay
    }

    /// The control messages kept, the newest last.
    static let controlMessageLogLimit = 300

    /// Notes a control message sent and how it ended, for the Debug menu's log. Reads aren't kept.
    func logControlMessage(_ message: any TandemMessages.Message, _ result: RequestResult) {
        guard message.props.characteristic == .control else { return }
        let ending: String =
            switch result {
            case .reply(let reply):
                "answered \(String(describing: type(of: reply.message))) "
                    + reply.message.cargo.map { String(format: "%02X", $0) }.joined()
                    + (reply.unverifiedSignature ? " (unverified)" : "")
            case .pumpError(let error): "error \(error.errorCodeId)"
            case .notSent(let reason): "not sent: \(reason)"
            case .unknown(let reason): "no answer: \(reason)"
            }
        logControlMessage(message, ending: ending)
    }

    /// Notes a cartridge step that wasn't sent, with the PumpStatus bits it was held back by.
    func logHeldBack(_ message: any TandemMessages.Message, pumpStatus: UInt32) {
        logControlMessage(message, ending: "not sent: pump status " + String(format: "%08X", pumpStatus))
    }

    private func logControlMessage(_ message: any TandemMessages.Message, ending: String) {
        let id = (controlMessageLog.last?.id ?? 0) + 1
        controlMessageLog.append(
            ControlMessageLogEntry(
                id: id, at: clock(), request: String(describing: type(of: message)), result: ending))
        if controlMessageLog.count > Self.controlMessageLogLimit {
            controlMessageLog.removeFirst(controlMessageLog.count - Self.controlMessageLogLimit)
        }
    }

    /// Empties the control-message log.
    public func clearControlMessageLog() {
        controlMessageLog = []
    }

    /// What the Debug menu shows of the history sync: the phone's held ranges and the pump's log bounds, read fresh.
    public func historyLogInfo() async -> DebugHistoryInfo {
        var info = DebugHistoryInfo(
            held: record.coverage.ranges, lastSynced: record.lastHistorySync, syncInterval: config.historySyncInterval)
        guard state.link.isConnected,
            case .reply(let reply) = await exchange(HistoryLogStatusRequest(), priority: .user),
            let status = reply.message as? HistoryLogStatusResponse
        else { return info }
        info.pumpEntries = Int(status.numEntries)
        info.pumpFirst = status.firstSequenceNum
        info.pumpLast = status.lastSequenceNum
        return info
    }
}

/// DEBUG builds only: the history sync's read-outs.
public struct DebugHistoryInfo: Sendable, Hashable {
    /// The pump's sequence numbers the phone holds.
    public var held: [ClosedRange<UInt32>]
    public var lastSynced: Date?
    public var syncInterval: TimeInterval
    public var pumpEntries: Int?
    public var pumpFirst: UInt32?
    public var pumpLast: UInt32?
}
#endif
