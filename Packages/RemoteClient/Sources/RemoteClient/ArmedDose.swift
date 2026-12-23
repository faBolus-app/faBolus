import Foundation
import RemoteProtocol
import faBolusCore

/// A dose fixed for the user to confirm, exactly as it was when they reviewed it. It is sent only while what was
/// reviewed still holds: anything that would change it is refused, never sent as the new amount.
public struct ArmedDose: Sendable, Hashable {
    /// The entry it came from, checked again at the last step.
    let draft: DoseDraft
    public internal(set) var armedAt: ClientTime
    public let milliunits: Int
    public let amount: BolusRequestPayload.Amount
    /// The reading the estimate used, or the one the user declined to correct from.
    public let glucoseMgdl: Int?
    public let includeStale: Bool
    public let declineCorrection: Bool
    /// The correction in the dose, below zero for a reduction; `nil` when there's none.
    public let correctionMilliunits: Int?
    /// The food's share: what an extended bolus may spread. `nil` when no food was entered.
    public let foodShareMilliunits: Int?
    /// What the user went on from, when the phone asked something about this dose.
    public private(set) var confirmed: [ConfirmationToken]
    /// The split, when the user chose to extend it.
    public private(set) var extended: ExtendedRequest?

    init(
        draft: DoseDraft, armedAt: ClientTime, milliunits: Int, amount: BolusRequestPayload.Amount,
        glucoseMgdl: Int? = nil, includeStale: Bool = false, declineCorrection: Bool = false,
        correctionMilliunits: Int? = nil, foodShareMilliunits: Int?, confirmed: [ConfirmationToken]
    ) {
        self.draft = draft
        self.armedAt = armedAt
        self.milliunits = milliunits
        self.amount = amount
        self.glucoseMgdl = glucoseMgdl
        self.includeStale = includeStale
        self.declineCorrection = declineCorrection
        self.correctionMilliunits = correctionMilliunits
        self.foodShareMilliunits = foodShareMilliunits
        self.confirmed = confirmed
    }

    /// How long a dose has been up before it can be confirmed, so nobody sends one they haven't seen.
    public static let settleSeconds = 0.8
    /// A confirmation older than this is started again.
    public static let lifetimeSeconds = 120

    /// Why a reviewed dose can't be sent now.
    public enum Block: Sendable, Hashable {
        case expired, changed
        /// A bolus can't be started at all now (`StartBlock`).
        case start(StartBlock)
    }

    func block(_ facts: ClientFacts, start: StartBlock?) -> Block? {
        if let start { return .start(start) }
        guard facts.now.seconds(since: armedAt) <= Self.lifetimeSeconds else { return .expired }
        // The same entry arms the same dose now, or something behind it moved: the reading, the IOB, the pump's
        // settings or limits, or carbs turned on or off.
        guard let again = draft.arm(facts, confirmed: confirmed), again.milliunits == milliunits,
            again.amount == amount, again.glucoseMgdl == glucoseMgdl, again.includeStale == includeStale,
            again.declineCorrection == declineCorrection
        else { return .changed }
        if let extended, again.split(.init(extended), facts) != extended { return .changed }
        return nil
    }

    // MARK: An extended bolus

    /// The choices offered for the food's insulin: each share now with the durations its later part may take.
    /// Empty when the pump takes no extended bolus from this remote, or this dose can't be spread.
    public func extendChoices(_ facts: ClientFacts) -> [Int: [TimeInterval]] {
        guard let offer = facts.payload?.extendedOffer else { return [:] }
        var out: [Int: [TimeInterval]] = [:]
        let durations = stride(
            from: ExtendedBolus.minimumDuration, through: TimeInterval(offer.longestSeconds),
            by: ExtendedBolus.durationStep)
        for percent in stride(from: 0, to: 100, by: ExtendedBolus.nowPercentStep) {
            let fit = durations.filter { split(.init(nowPercent: percent, duration: $0), facts) != nil }
            if !fit.isEmpty { out[percent] = fit }
        }
        return out
    }

    /// The split for a choice, by the phone's own rules; `nil` when it doesn't fit.
    public func split(_ choice: ExtendedBolus.Choice, _ facts: ClientFacts) -> ExtendedRequest? {
        guard let offer = facts.payload?.extendedOffer, let food = foodShareMilliunits,
            choice.duration <= TimeInterval(offer.longestSeconds)
        else { return nil }
        // The offer's longest duration is how the phone says what the pump's Control-IQ state allows.
        let plan = ExtendedBolus.plan(
            totalUnits: Double(milliunits) / 1000, foodUnits: Double(food) / 1000, choice: choice,
            step: Double(offer.stepMilliunits) / 1000,
            controlIQEnabled: TimeInterval(offer.longestSeconds) < ExtendedBolus.longestDuration)
        guard case .success(let split) = plan else { return nil }
        return ExtendedRequest(
            nowPercent: choice.nowPercent, durationSeconds: Int(choice.duration),
            nowMilliunits: Int((split.nowUnits * 1000).rounded()),
            laterMilliunits: Int((split.laterUnits * 1000).rounded()))
    }

    /// Spreads the dose (`nil`: all of it now). The user then reviews the split, so the time to confirm starts
    /// again, but never for one that had already run out. False, changing nothing, when it doesn't fit.
    public mutating func extend(_ choice: ExtendedBolus.Choice?, _ facts: ClientFacts) -> Bool {
        guard let choice else {
            extended = nil
            return true
        }
        guard facts.now.seconds(since: armedAt) <= Self.lifetimeSeconds, let split = split(choice, facts) else {
            return false
        }
        extended = split
        armedAt = facts.now
        return true
    }

    /// The same dose to confirm again, naming what the phone asked and the user went on from.
    func again(confirming asked: [ConfirmationToken], now: ClientTime) -> ArmedDose {
        var next = self
        next.confirmed = asked
        next.armedAt = now
        return next
    }

    func payload(id: String, sentAt: Int) -> BolusRequestPayload {
        BolusRequestPayload(
            requestId: id, sentAt: sentAt, amount: amount, glucoseMgdl: glucoseMgdl, includeStaleGlucose: includeStale,
            confirmed: confirmed, declineCorrection: declineCorrection, extended: extended, noScreenPump: true)
    }
}

extension ExtendedBolus.Choice {
    init(_ split: ExtendedRequest) {
        self.init(nowPercent: split.nowPercent, duration: TimeInterval(split.durationSeconds))
    }
}
