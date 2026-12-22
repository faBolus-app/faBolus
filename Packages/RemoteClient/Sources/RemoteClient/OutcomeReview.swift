import RemoteProtocol

/// Reviewing a bolus whose outcome is unknown, on a pump with no screen of its own: what faBolus sent beside the
/// pump's last bolus and IOB, read just now, and clearing its block. The phone clears only what the review listed,
/// and only while that reading is fresh.
public struct OutcomeReview: Sendable, Hashable {
    public enum Stage: Sendable, Hashable {
        case reading
        case shown(UnknownReviewPayload.Review)
        case none(UnknownReviewProblemToken)
        case clearing(UnknownReviewPayload.Review)
        case answered(ClearUnknownResultToken)
        case noAnswer
    }

    public private(set) var stage: Stage = .reading
    let reviewId: String
    private(set) var clearId: String?
    private var askedAt: ClientTime
    private var lastSendAt: ClientTime

    /// How long the phone's reading of the pump stays usable for a clear.
    static let usableSeconds = 120
    static let resendSeconds = 10
    static let noAnswerSeconds = 60

    init(id: String, now: ClientTime) {
        reviewId = id
        askedAt = now
        lastSendAt = now
    }

    /// The message still waiting for its answer, for sending again.
    var asking: RemoteMessage? {
        switch stage {
        case .reading: return .reviewUnknown(ReviewUnknownPayload(requestId: reviewId))
        case .clearing:
            return clearId.map { .clearUnknown(ClearUnknownPayload(requestId: $0, reviewId: reviewId)) }
        default: return nil
        }
    }

    /// The review may be cleared: shown, and its reading still fresh by the phone's clock.
    public func canClear(_ facts: ClientFacts) -> Bool {
        guard case .shown(let review) = stage, let status = facts.status else { return false }
        return (0...Self.usableSeconds).contains(status.phoneNow(facts.now) - review.readAt)
    }

    mutating func clear(id: String, _ facts: ClientFacts) -> Bool {
        guard canClear(facts), case .shown(let review) = stage else { return false }
        clearId = id
        askedAt = facts.now
        lastSendAt = facts.now
        stage = .clearing(review)
        return true
    }

    mutating func notSent() { stage = .noAnswer }

    mutating func resendDue(now: ClientTime) -> Bool {
        guard asking != nil, now.seconds(since: lastSendAt) >= Self.resendSeconds else { return false }
        lastSendAt = now
        return true
    }

    /// True when it gave up waiting.
    mutating func waited(now: ClientTime) -> Bool {
        guard asking != nil, now.seconds(since: askedAt) > Self.noAnswerSeconds else { return false }
        stage = .noAnswer
        return true
    }

    /// The answer to the ask still waiting; another is ignored.
    mutating func apply(_ answer: UnknownReviewPayload) -> Bool {
        guard stage == .reading, answer.requestId == reviewId else { return false }
        switch answer.answer {
        case .review(let review): stage = .shown(review)
        case .none(let problem): stage = .none(problem)
        }
        return true
    }

    mutating func apply(_ answer: ClearUnknownResultPayload) -> Bool {
        guard case .clearing = stage, answer.requestId == clearId else { return false }
        stage = .answered(answer.result)
        return true
    }
}
