import Foundation
import RemoteProtocol

/// The bolus request this remote sent, and where it stands. The phone is the authority: this only shows what it
/// says, sends the same request again until the phone has it, and keeps asking until it is settled. It is saved
/// before it is sent, so a remote that quit still asks.
public struct SentBolus: Sendable, Hashable {
    public enum Stage: Sendable, Hashable {
        /// Sent, nothing heard yet.
        case sending
        /// Nothing went out: the phone wasn't connected.
        case notSent
        /// Nothing heard for too long. It may have been delivered.
        case noAnswer
        case phone(OutcomeToken)
    }

    public let payload: BolusRequestPayload
    public private(set) var stage: Stage = .sending
    public private(set) var requestedMilliunits: Int?
    public private(set) var deliveredMilliunits: Int?
    /// The phone's words for a refusal, a failure or an unknown outcome.
    public private(set) var message: String?
    /// What the phone asks the user to confirm before this dose goes.
    public private(set) var confirm: [ConfirmationToken] = []
    /// The user cancelled it. Kept with the request, so a remote that restarts never sends again a dose the user
    /// has cancelled.
    public private(set) var cancelled = false
    /// When the stage last changed; `nil` for one loaded from an earlier run.
    public private(set) var changedAt: ClientTime?

    private let sentAt: ClientTime
    private var lastSendAt: ClientTime
    /// When the phone last said anything about it, or it was sent.
    private var heardAt: ClientTime

    /// The phone refuses a request older than this; sending again stops then.
    static let freshSeconds = 120
    static let resendSeconds = 10
    /// With no word this long after sending, this side says it has no answer. Never that nothing was delivered.
    static let noAnswerSeconds = 150
    /// The phone answers every poll that names a request it knows, so this long without a word partway means it
    /// lost the request.
    static let quietSeconds = 60
    /// Past this a request isn't asked about any more (an extended bolus's own duration is added).
    static let askSeconds = 1800
    /// How long the main screen says how it ended.
    static let resultSeconds = 60

    init(_ payload: BolusRequestPayload, milliunits: Int, now: ClientTime) {
        self.payload = payload
        requestedMilliunits = milliunits
        sentAt = now
        lastSendAt = now
        heardAt = now
        changedAt = now
    }

    public var id: String { payload.requestId }

    /// Sent and not yet settled or given up on. An unknown outcome or no answer doesn't hold the next bolus here:
    /// the phone blocks one itself while an outcome is unknown.
    public var isGoing: Bool {
        switch stage {
        case .sending, .phone(.received), .phone(.accepted), .phone(.delivering): return true
        default: return false
        }
    }

    public var isSettled: Bool {
        switch stage {
        case .notSent: return true
        case .phone(let token): return token.isFinal
        case .sending, .noAnswer: return false
        }
    }

    /// The user has to read or answer how it ended. Not a refusal of one they cancelled themselves.
    public var needsUser: Bool {
        switch stage {
        case .notSent, .noAnswer, .phone(.unknown): return true
        case .phone(.refused), .phone(.failed): return !cancelled
        default: return false
        }
    }

    /// It may have been delivered, and nobody has said: worth knowing before the next one.
    public var isUnresolved: Bool { stage == .noAnswer || stage == .phone(.unknown) }

    /// Whether this request's extended bolus is in its later part, beside which the phone may allow another.
    var isExtendedDelivering: Bool { payload.extended != nil && stage == .phone(.delivering) }

    /// So lately that a click may still belong to the one that sent it.
    func isJustSent(_ now: ClientTime) -> Bool { now.uptime - sentAt.uptime < 1 }

    public func changedRecently(_ now: ClientTime) -> Bool {
        changedAt.map { now.seconds(since: $0) < Self.resultSeconds } ?? false
    }

    /// The phone asked something about it, recently enough that the user is still at it.
    public func isConfirmable(_ now: ClientTime) -> Bool {
        guard !confirm.isEmpty, changedAt != nil, stage == .phone(.failed) || stage == .phone(.refused) else {
            return false
        }
        return now.seconds(since: sentAt) <= ArmedDose.lifetimeSeconds
    }

    // MARK: Moves

    private mutating func move(to stage: Stage, now: ClientTime) {
        self.stage = stage
        changedAt = now
    }

    mutating func notSent(now: ClientTime) { move(to: .notSent, now: now) }

    /// Notes a cancel. A request the phone hasn't acknowledged is then never sent again: the cancel names it, so a
    /// copy already on its way is refused there.
    mutating func cancel() { if isGoing { cancelled = true } }

    /// Whether to send the request again now; notes that it was.
    mutating func resendDue(now: ClientTime) -> Bool {
        guard stage == .sending, !cancelled, now.seconds(since: sentAt) <= Self.freshSeconds,
            now.seconds(since: lastSendAt) >= Self.resendSeconds
        else { return false }
        lastSendAt = now
        return true
    }

    /// Gives up waiting once nothing has been heard for too long. True when that changed it.
    mutating func waited(now: ClientTime) -> Bool {
        let quiet = stage == .sending || (isGoing && now.seconds(since: heardAt) > Self.quietSeconds)
        guard quiet, now.seconds(since: sentAt) > Self.noAnswerSeconds else { return false }
        move(to: .noAnswer, now: now)
        return true
    }

    /// The request a poll names, so the phone says again where it stands; `nil` once it isn't worth asking.
    func asks(now: ClientTime) -> Bool {
        !isSettled && now.seconds(since: sentAt) <= Self.askSeconds + (payload.extended?.durationSeconds ?? 0)
    }

    /// The phone's word on it, applied only when it moves the request forward. True when it did.
    mutating func apply(_ outcome: BolusOutcomePayload, now: ClientTime) -> Bool {
        guard outcome.requestId == id else { return false }
        heardAt = now
        switch stage {
        case .sending, .noAnswer: break
        case .notSent: return false
        case .phone(let current): guard current.canMove(to: outcome.outcome) else { return false }
        }
        move(to: .phone(outcome.outcome), now: now)
        requestedMilliunits = outcome.requestedMilliunits ?? requestedMilliunits
        deliveredMilliunits = outcome.deliveredMilliunits
        message = outcome.message
        confirm = outcome.confirm
        return true
    }

    // MARK: Saved

    private struct Saved: Codable {
        var message: String
        var stage: String
        var sentAt: Int
        var requested: Int?
        var delivered: Int?
        var text: String?
        var cancelled: Bool
    }

    var saved: Data? {
        let name: String
        switch stage {
        case .sending: name = "sending"
        case .notSent: name = "notSent"
        case .noAnswer: name = "noAnswer"
        case .phone(let token): name = token.rawValue
        }
        return try? JSONEncoder().encode(
            Saved(
                message: RemoteMessage.bolus(payload).wire.canonicalJSON, stage: name, sentAt: sentAt.wall,
                requested: requestedMilliunits, delivered: deliveredMilliunits, text: message, cancelled: cancelled))
    }

    /// One saved by an earlier run, unless it's unreadable or already settled. The phone gets a full quiet window
    /// from `now` to answer about it.
    init?(saved data: Data, now: ClientTime) {
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data),
            let wire = try? WireValue(json: Data(saved.message.utf8)),
            case .message(.bolus(let payload)) = RemoteMessage.receive(wire)
        else { return nil }
        self.payload = payload
        // By the wall clock, the only one that outlives the process; one set back makes it look just sent, and
        // the phone judges the request's age itself.
        let age = Double(max(0, now.wall - saved.sentAt))
        sentAt = ClientTime(wall: min(saved.sentAt, now.wall), uptime: now.uptime - age)
        lastSendAt = sentAt
        heardAt = now
        requestedMilliunits = saved.requested
        deliveredMilliunits = saved.delivered
        message = saved.text
        cancelled = saved.cancelled
        switch saved.stage {
        case "sending": stage = .sending
        case "notSent": return nil
        case "noAnswer": stage = .noAnswer
        default:
            guard let token = OutcomeToken(rawValue: saved.stage), !token.isFinal else { return nil }
            stage = .phone(token)
        }
    }
}
