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

/// DEBUG builds only: a delay the Debug menu puts on one request, by its name (`PumpSession.delayableRequests`), as
/// Tandem's developer menu delays a chosen command.
public struct RequestDelay: Sendable, Hashable, Codable {
    public var request: String
    public var seconds: Double

    public init(request: String, seconds: Double) {
        self.request = request
        self.seconds = seconds
    }

    func applies(to message: any TandemMessages.Message) -> Bool {
        seconds > 0 && String(describing: type(of: message)) == request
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
    /// The pump's clock as last read, seconds since Tandem's epoch by its own wall clock.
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

    /// The checks every developer write makes first: offered, at the pump's API floor, and no bolus going (an
    /// untested write would wait behind it for hours).
    private func developerWriteRefusal(_ write: DeveloperWrite) -> DeveloperWriteRefusal? {
        guard managesDeveloperWrites else { return .notOffered }
        guard write.meetsMinimumAPI(connectionAPIVersion) else { return .pumpTooOld }
        return bolusUnderway ? .bolusUnderway : nil
    }

    /// Resets the pump to its factory state (FactoryResetB with Tandem's key, the pump's serial and shelf mode
    /// off), as Tandem's Mobi app's developer menu does: only at API 3.3 or later and with insulin stopped, read
    /// fresh. `typedSerial` must be the connected pump's serial. The caller forgets the pump once it is taken.
    public func factoryReset(typedSerial: String) async -> DeveloperWriteOutcome {
        if let refusal = developerWriteRefusal(.factoryReset) { return .refused(refusal) }
        guard let serial = identity?.unit?.serialNumber,
            typedSerial.trimmingCharacters(in: .whitespaces) == String(serial)
        else { return .refused(.serialMismatch) }
        guard let status = await freshPumpStatus() else { return .refused(.checkNotRead) }
        if status.isDeliveringTherapy { return .refused(.insulinRunning) }
        return .sent(
            await signedWrite(FactoryResetBRequest(serialNumber: serial)) {
                Self.emptyReplyStatus(($0 as? FactoryResetBResponse)?.cargo)
            })
    }

    /// Puts the pump into shelf mode (ActivateShelfMode), as Tandem's Mobi app's developer menu does: at API 3.0
    /// or later, with no other check (its app makes none).
    public func activateShelfMode() async -> DeveloperWriteOutcome {
        if let refusal = developerWriteRefusal(.shelfMode) { return .refused(refusal) }
        return .sent(
            await signedWrite(ActivateShelfModeRequest()) {
                Self.emptyReplyStatus(($0 as? ActivateShelfModeResponse)?.cargo)
            })
    }

    /// Sends a test-firmware request (TipsControlGenericTest), only when a fresh read of the pump's control features
    /// reports the test, as Tandem's Mobi app checks first. Which bit marks it isn't known, so none goes yet
    /// (`DeveloperTestRequest.featureBit`).
    public func sendTestRequest(_ test: DeveloperTestRequest) async -> DeveloperWriteOutcome {
        if let refusal = developerWriteRefusal(.testRequest) { return .refused(refusal) }
        guard let bit = DeveloperTestRequest.featureBit else { return .refused(.testFeatureUnknown) }
        guard case .reply(let reply) = await exchange(PumpFeaturesV2Request(input: 2), priority: .user),
            let features = reply.message as? PumpFeaturesV2Response, features.cargo.count >= 6,
            features.supportedFeatureIndexId == 2
        else { return .refused(.checkNotRead) }
        guard features.pumpFeaturesBitmask & (1 << bit) != 0 else { return .refused(.testFeatureOff) }
        let p = test.parameters
        let request = SendTipsControlGenericTestRequest(
            param1: p[0], param2: p[1], param3: p[2], param4: p[3], param5: p[4], param6: p[5])
        return .sent(await signedWrite(request) { ($0 as? SendTipsControlGenericTestResponse)?.status })
    }

    /// FactoryResetB's and ActivateShelfMode's replies carry no field in pumpX2's layout: a reply with no cargo is
    /// the pump taking it, and a status byte, where one comes, decides. A missing reply says nothing.
    static func emptyReplyStatus(_ cargo: [UInt8]?) -> Int? {
        guard let cargo else { return nil }
        return cargo.first.map(Int.init) ?? 0
    }

    /// Reads the pump's alarms once (AlarmStatus), as Tandem's Mobi app's developer menu does; nil when it doesn't
    /// answer. The reply also updates the alerts as any alarm read does.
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

    /// Drops the link and connects again to the stored pairing, as Tandem's developer menu's Force Disconnect does.
    /// No pump message.
    public func forceDisconnect() async {
        await connection.stop()
        await connectToStoredPairing()
    }

    /// The MCU types the software read asks about. The values a Mobi takes aren't on record: each reply names its
    /// own, and that is what is shown.
    static let softwareInfoMCUTypes = [0, 1]

    /// Reads the pump's version and, on a Mobi, each MCU's software and the Bluetooth SoftDevice's version, as
    /// Tandem's developer menu shows them. A read that doesn't come back leaves its rows empty. A t:slim is sent
    /// only PumpVersion, which its handshake reads already: the others have no record on it (BleSoftwareInfo drew an
    /// op-77 from one).
    public func readPumpInfo() async -> DebugPumpInfo {
        var info = DebugPumpInfo()
        info.pumpClock = pumpClock?.pumpTime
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

    /// The requests the Debug menu can delay: every one the session sends, by name.
    public static var delayableRequests: [String] { Array(Set(commandNames.values)).sorted() }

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
