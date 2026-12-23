import Foundation
import TandemBLE
import TandemLink
import TandemMessages
import faBolusCore

/// The link the session reaches the pump through: the phone's own (TandemKit's `PumpConnection`), or a watch that
/// holds the pump's pairing itself and passes the session's requests on. The session does the same either way, and
/// asks only this much of it.
@MainActor
public protocol PumpLink: AnyObject, Sendable {
    /// The link's events, in order. One consumer.
    var events: AsyncStream<LinkEvent> { get }
    /// The link's clock, which its times are read against.
    var now: LinkTime { get }
    var phase: LinkPhase { get }
    /// What's known of each pump's commands, to be kept with the pairing.
    var support: SupportMatrix { get }
    /// Commands not sent for now, after errors that say nothing.
    var sittingOut: Set<MessageKey> { get }
    /// The pump on this connection as far as it has said, a connection still in its handshake included.
    var identity: PumpIdentity? { get }
    /// The last pump that was ready.
    var lastIdentity: PumpIdentity? { get }
    /// How long a connection has to last before it counts as holding.
    var holdWindow: Double { get }
    /// The pump's clock as the link read it before it was ready, and when by `now`.
    var clockReading: (pumpTime: UInt32, receivedAt: LinkTime)? { get }
    /// The pairing step a pump found by the scan advertises.
    func pairingStep(of peripheralID: UUID) -> PumpPairingStep?

    func connect(to target: PumpTarget, support: SupportMatrix)
    func scanForPairing()
    /// Closes the link and stops reconnecting.
    func stop()
    func setAppActive(_ active: Bool)
    /// Forgets the recorded result for a command, so it's tried again.
    func retest(_ key: MessageKey)
    /// Sends `message` and waits for how it ended. `allowing` is the highest risk this one call grants.
    func send(_ message: any TandemMessages.Message, allowing: OperationRisk, deadline: Double) async -> RequestResult
}

extension PumpConnection: PumpLink {
    public var phase: LinkPhase { state.phase }
    public var support: SupportMatrix { state.support }
    public var sittingOut: Set<MessageKey> { state.sittingOut }
    public var identity: PumpIdentity? { state.connection?.identity }
    public var lastIdentity: PumpIdentity? { state.lastIdentity }
    public var holdWindow: Double { state.holdWindow }
    public var clockReading: (pumpTime: UInt32, receivedAt: LinkTime)? {
        state.connection?.clock.map { ($0.pumpTime, $0.receivedAt) }
    }
    public func pairingStep(of peripheralID: UUID) -> PumpPairingStep? {
        state.pairingCandidates[peripheralID]?.advertisement.pairingStep.flatMap {
            PumpPairingStep(rawValue: $0.rawValue)
        }
    }
}
