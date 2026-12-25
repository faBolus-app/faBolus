#if DEBUG
import Foundation
import PumpSession
import faBolusCore

/// DEBUG builds only: the Debug menu's overrides, saved in the settings' defaults and read at launch. Every one is
/// off by default.
public struct DebugOverrides: Sendable, Hashable, Codable {
    /// The API window for a Mobi, changed.
    public var mobiAPIWindow = MobiAPIWindowOverride()
    /// The Debug menu may send the developer writes to a Mobi.
    public var developerWrites = false
    /// A delay on one request.
    public var requestDelay: RequestDelay?
    /// The scripted pump answers a sensor-type change with this acknowledgement (byte 1) in place of its own.
    public var fakeSensorTypeAcknowledgement: Int?
    /// The scripted pump never answers a G7 join.
    public var fakeG7JoinTimeout = false

    public init() {}

    static let key = "debugOverrides"

    /// The overrides saved in `defaults`, or none.
    public init(defaults: UserDefaults) {
        self = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// The session's configuration with the overrides that take effect at launch: the API window and the
    /// developer writes, which the link is built with, and the request delay.
    func apply(to configuration: inout PumpSession.Configuration) {
        if mobiAPIWindow.overrides { configuration.support.mobiAPIWindowOverride = mobiAPIWindow }
        configuration.support.allowsDeveloperWrites = developerWrites
        configuration.requestDelay = requestDelay
    }

    /// A refusal the fake sensor-type reply can carry.
    public struct SensorTypeAcknowledgement: Sendable, Hashable, Identifiable {
        public let code: Int
        public let label: String
        public var id: Int { code }
    }

    /// The acknowledgements known for a sensor-type change, which the fake reply offers.
    public static let sensorTypeAcknowledgements = [
        (1, "A session is running"), (2, "Not a sensor type"), (3, "Pump malfunction"), (4, "No support package"),
        (5, "Wrong screen state")
    ].map { SensorTypeAcknowledgement(code: $0.0, label: $0.1) }
}

/// DEBUG builds only: how a developer write went, in faBolus's words.
public struct DeveloperWriteResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
}

/// DEBUG builds only: the link's read-outs for the Debug menu's pump info.
public struct DebugLinkInfo: Sendable, Hashable {
    public let phase: String
    public let connectAttempts: Int
    public let failedConnects: Int
    /// Failures in a row since the link last held.
    public let flaps: Int
    /// How long the last reconnect took, seconds.
    public let lastReconnect: Double?
    /// How long the open connection has been ready, seconds.
    public let readyFor: Double?
}

// MARK: - The Debug menu

extension AppModel {
    /// The overrides saved for the next launch.
    public var debugOverrides: DebugOverrides {
        get { DebugOverrides(defaults: environment.settingsDefaults) }
        set {
            newValue.save(to: environment.settingsDefaults)
            let session = session
            let delay = newValue.requestDelay
            // The delay is the one override that applies at once; the others need the link built again.
            Task { await session.setRequestDelay(delay) }
        }
    }

    /// The developer writes were turned on for this launch.
    public var developerWritesOnThisLaunch: Bool { session.support.allowsDeveloperWrites }

    /// The one place the Debug menu's write buttons ask: nil when they may be pressed, else why not. A Mobi
    /// connected with the developer writes on for this launch; never a t:slim.
    public var developerWritesUnavailableReason: String? {
        guard pairing != nil, display.capabilities.managementActions.contains(.developerWrites),
            pump.link == .connected
        else { return DeveloperMenuCopy.writesOffReason }
        return nil
    }

    /// What the dashboard says while this launch runs with the Mobi API window overridden; nil while it doesn't.
    public var overriddenMobiAPIWindow: String? {
        guard session.support.mobiAPIWindowOverride?.overrides == true else { return nil }
        return DeveloperMenuCopy.windowInForce(session.support.mobiAPIWindow)
    }

    /// Resets the pump to its factory state, then forgets it. Only with insulin stopped (a fresh read) and
    /// `typedSerial` the pump's serial, and, for a pump that pairs again only on its charging pad, once the user was
    /// shown `unpairWarning` (`chargingPadWarned`): checked before anything is sent, as every path that lets go of
    /// such a pump checks it.
    public func factoryReset(typedSerial: String, chargingPadWarned: Bool = false) async -> DeveloperWriteResult {
        if let denied = developerWriteDenial() { return denied }
        if let warning = unpairWarning, !chargingPadWarned {
            return DeveloperWriteResult(succeeded: false, message: warning)
        }
        let outcome = await session.factoryReset(typedSerial: typedSerial)
        guard case .sent(.accepted) = outcome else { return Self.result(outcome, .factoryReset) }
        // The pump has forgotten this phone: faBolus forgets it too, with its words if it refuses.
        if let refusal = await forgetPump(chargingPadWarned: true) {
            return DeveloperWriteResult(succeeded: true, message: refusal)
        }
        return Self.result(outcome, .factoryReset)
    }

    public func activateShelfMode() async -> DeveloperWriteResult {
        if let denied = developerWriteDenial() { return denied }
        return Self.result(await session.activateShelfMode(), .shelfMode)
    }

    public func sendTestRequest(_ test: DeveloperTestRequest) async -> DeveloperWriteResult {
        if let denied = developerWriteDenial() { return denied }
        return Self.result(await session.sendTestRequest(test), .testRequest)
    }

    /// The access policy's word on a developer write, as on every write: nil when it may go.
    private func developerWriteDenial() -> DeveloperWriteResult? {
        let decision = AccessPolicy.evaluate(.debugPumpWrite, surface: .phoneUI, context: access)
        guard let reason = decision.reason else { return nil }
        return DeveloperWriteResult(succeeded: false, message: reason.userMessage)
    }

    static func result(_ outcome: DeveloperWriteOutcome, _ write: DeveloperWrite) -> DeveloperWriteResult {
        switch outcome {
        case .refused(let refusal):
            return DeveloperWriteResult(succeeded: false, message: DeveloperMenuCopy.refused(refusal, write))
        case .sent(let sent):
            return DeveloperWriteResult(succeeded: sent == .accepted, message: DeveloperMenuCopy.sent(sent, write))
        }
    }

    public func readAlarmStatus() async -> DebugAlarmStatus? { await session.readAlarmStatus() }

    public func forceDisconnect() async { await session.forceDisconnect() }

    /// A bolus is going or being answered: dropping the link then would only leave its outcome unknown.
    public var bolusGoingForDebugMenu: Bool { bolusGoingForManagement }

    public func readPumpInfo() async -> DebugPumpInfo { await session.readPumpInfo() }

    /// The link's state, attempts and timings.
    public func debugLinkInfo() async -> DebugLinkInfo {
        let link = await session.linkState()
        let now = connection.now
        return DebugLinkInfo(
            phase: String(describing: link.phase), connectAttempts: link.telemetry.connectAttempts,
            failedConnects: link.telemetry.failedConnects, flaps: link.ladder.flaps,
            lastReconnect: link.telemetry.lastReconnectDuration,
            readyFor: link.connection?.readyAt.map { now - $0 })
    }

    public func controlMessageLog() async -> [ControlMessageLogEntry] { await session.controlMessageLog }

    public func clearControlMessageLog() async { await session.clearControlMessageLog() }

    public func historyLogInfo() async -> DebugHistoryInfo { await session.historyLogInfo() }
}
#endif
