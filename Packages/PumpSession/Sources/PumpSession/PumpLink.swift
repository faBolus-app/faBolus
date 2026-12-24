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
    var happenings: AsyncStream<PumpLinkEvent> { get }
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

/// What a link tells the session.
public enum PumpLinkEvent: Sendable, Equatable {
    case link(LinkEvent)
    /// The connection closed. The phone's own link says so as `LinkEvent.disconnected`, with a span only it can give.
    case dropped(DisconnectReason)
    /// The pump that the watch holds the pairing of, or that it holds none.
    case watchHolds(WatchHolding?)
    /// The watch's last bolus. Told once for each.
    case watchGave(GivenBolus)
    /// The watch's user wants the pump there. `WatchHeldPump.answer` says what came of it.
    case watchWantsPump(UInt32)
}

/// The pump a watch holds, as far as it has said.
public struct WatchHolding: Sendable, Equatable {
    public enum Link: Sendable, Equatable {
        case away, ready
        /// The pump no longer takes the watch's pairing: another device has paired with it since.
        case refused
    }
    public var model: faBolusCore.PumpModel
    /// Known once the watch has been connected to it.
    public var serial: UInt32?
    public var link: Link

    public init(model: faBolusCore.PumpModel, serial: UInt32?, link: Link) {
        self.model = model
        self.serial = serial
        self.link = link
    }
}

/// What came of asking the one that holds the pump to let go of it, so that the other can pair with it.
public enum LetGoAnswer: Sendable, Equatable {
    /// It holds no pump, now or already before.
    case letGo
    /// A bolus is under way.
    case keptForBolus
    /// Nobody knows yet whether a bolus was given.
    case keptForUnknownBolus
    /// Its pairing couldn't be deleted.
    case notDeleted
    /// It didn't answer, or isn't there to ask.
    case noAnswer
}

/// The way to a pump through a watch that can hold its pairing.
@MainActor
public protocol WatchHeldPump: PumpLink {
    /// Asks the watch to let go of its pump.
    func letGo() async -> LetGoAnswer
    /// Says what came of `PumpLinkEvent.watchWantsPump`, and which bolus this phone gave last.
    func answer(_ id: UInt32, _ answer: LetGoAnswer, lastBolus: GivenBolus?)
}

extension PumpConnection: PumpLink {
    public var happenings: AsyncStream<PumpLinkEvent> {
        let events = events
        return AsyncStream {
            for await event in events { return .link(event) }
            return nil
        }
    }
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
