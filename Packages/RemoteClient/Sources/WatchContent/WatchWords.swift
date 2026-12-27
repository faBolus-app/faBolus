import Foundation
import RemoteClient
import RemoteContent
import RemoteProtocol
import StatusContent
import faBolusCore

/// The watch's words, short enough for its buttons. They are the Garmin app's, so both watches read alike.
public enum WatchWords {
    /// "1.25 U", as the bolus screens say a dose.
    public static func units(_ milliunits: Int) -> String { formatUnits(Double(milliunits) / 1000) }

    /// Why a bolus can't be started, on the button.
    public static func block(_ block: StartBlock, reviewable: Bool = false) -> String {
        switch block {
        case .phoneTooOld: return "Update faBolus on iPhone"
        case .remoteTooOld: return "Update the watch app"
        case .phoneNotConnected: return "iPhone not connected"
        case .phoneNotAnswering: return "No reply from faBolus"
        case .phoneCantHear: return "iPhone can't hear the watch"
        case .off, .phone(.watchBolusOff): return "Bolusing off (iPhone)"
        case .readOnly, .phone(.readOnly): return "Read-only"
        case .requestGoing, .phone(.bolusInProgress): return "Bolus in progress"
        case .phone(.pumpNotConnected): return "Pump not connected"
        case .phone(.cartridgeNotReady): return "Cartridge not ready"
        case .phone(.pumpCannotBolus): return "Pump can't bolus"
        case .phone(.outcomeUnknown): return reviewable ? "Review last bolus" : "Check last bolus"
        case .phone(.deliveryLocked): return "Delivery locked"
        case .phone(.remoteBolusNotOffered): return "Bolus on the iPhone"
        }
    }

    /// Why a dose fixed for confirming can't go now. Nothing was sent, and the user starts over.
    public static func block(_ block: ArmedDose.Block) -> String {
        switch block {
        case .expired: return "Expired"
        case .changed: return "Dose changed"
        case .start(let start): return Self.block(start)
        }
    }

    /// The way to the pump, on the screen without a bolus button.
    @MainActor public static func link(_ client: RemoteClient) -> String {
        switch client.contact.mismatch {
        case .phoneTooOld: return block(.phoneTooOld)
        case .remoteTooOld: return block(.remoteTooOld)
        case nil: break
        }
        guard client.contact.connected else { return block(.phoneNotConnected) }
        guard client.contact.isLive(now: client.now), let status = client.status, !status.isKept else {
            return "Waiting for iPhone"
        }
        switch status.payload.pumpLink {
        case .connected: return "Pump connected"
        case .scanning, .connecting, .authenticating: return "Connecting to the pump"
        case .disconnected: return "Pump not connected"
        }
    }

    // MARK: The request

    /// The line over the bolus button: what this watch's request is doing and for a minute how it ended, or a bolus going
    /// from anywhere else. Not one the phone last spoke of long ago, which the button says.
    @MainActor public static func line(_ client: RemoteClient) -> BolusWords.Line? {
        let noScreen = BolusWords.noPumpScreen(client)
        if let sent = client.sent, sent.isGoing || sent.changedRecently(client.now) {
            switch sent.stage {
            case .phone(.refused), .phone(.failed), .phone(.unknown), .noAnswer, .notSent:
                if sent.cancelled, sent.stage != .phone(.unknown), sent.stage != .noAnswer {
                    return .init(text: "Cancelled", tone: .warning)
                }
                let isQuestion = sent.isConfirmable(client.now)
                return .init(
                    text: isQuestion ? "iPhone asks to confirm" : headline(sent, client.now),
                    tone: isQuestion || sent.isUnresolved ? .warning : .bad)
            default: return BolusWords.line(sent, client.facts, noPumpScreen: noScreen)
            }
        }
        guard client.status?.payload.activeBolus != nil, client.contact.isLive(now: client.now) else { return nil }
        return BolusWords.line(client)
    }

    /// The request's own screen.
    public static func headline(_ sent: SentBolus, _ now: ClientTime) -> String {
        switch sent.stage {
        case .sending: return "Sending"
        case .notSent: return "Not sent"
        case .noAnswer: return "No answer"
        case .phone(.received), .phone(.accepted): return "Starting"
        case .phone(.delivering): return "Delivering"
        case .phone(.delivered): return "Delivered"
        case .phone(.stopped): return "Stopped"
        case .phone(.refused): return "Pump refused"
        case .phone(.failed): return sent.isConfirmable(now) ? "Confirm" : "Not delivered"
        case .phone(.unknown): return "Outcome unknown"
        }
    }

    // MARK: The entry

    /// Under the food: the dose it comes to, both doses the question will offer, or why there is none.
    public static func preview(_ draft: DoseDraft, _ facts: ClientFacts) -> String {
        if let problem = draft.problem(facts) {
            switch problem {
            case .waiting: return "Waiting for pump settings"
            case .enterFoodAgain: return facts.carbsOff ? "Carbs now off: enter units" : "Carbs now on: enter grams"
            case .glucoseTooLow: return "Too low for a carb dose"
            case .glucoseTooHigh: return "Too high for a carb dose"
            case .settingsUnusable: return "Calculator unavailable"
            }
        }
        if case .correction(_, let with, let without)? = draft.question(facts) {
            return "\(dose(with, facts)) or \(dose(without, facts))"
        }
        if draft.isOverLimit(facts) { return "Over the \(units(facts.dialMaxMilliunits)) limit" }
        return draft.dose(facts).map(units) ?? "Calculator unavailable"
    }

    private static func dose(_ milliunits: Int, _ facts: ClientFacts) -> String {
        milliunits > facts.dialMaxMilliunits ? "over limit" : units(milliunits)
    }

    /// Why the dose is what it is. While a question about the correction is still to come it says that, rather than that
    /// the dose was changed.
    public static func message(_ draft: DoseDraft, _ facts: ClientFacts) -> String? {
        if case .correction(let above, _, _)? = draft.question(facts) {
            return above ? "Correction asked next" : "Reduction asked next"
        }
        return draft.isOverLimit(facts) ? nil : draft.message(facts)
    }

    /// "Pump suspended" while the pump delivers nothing, marked once that is old; `nil` otherwise. Basal-IQ's stop still
    /// takes a bolus.
    public static func suspended(_ facts: ClientFacts, short: Bool = false) -> String? {
        guard let status = facts.status, let basal = status.payload.basal, basal.value == .suspended else { return nil }
        let window = facts.config?.pumpStatusStaleMinutes ?? 0
        let isOld = window <= 0 || status.age(basal, now: facts.now) > window * 60
        return (short ? "Suspended" : "Pump suspended") + (isOld ? " (old)" : "")
    }

    // MARK: The questions

    /// The two answers, each with the whole dose it gives. The first corrects.
    public struct Answer: Sendable, Equatable, Identifiable {
        public var yes: Bool
        public var label: String
        /// "Over limit" when it can't be chosen.
        public var dose: String
        public var isOffered: Bool
        public var id: Bool { yes }
    }

    public static func answers(_ question: DoseDraft.Question, _ facts: ClientFacts) -> [Answer] {
        let none = facts.carbsOff ? "No correction" : "Carbs only"
        func answer(_ yes: Bool, _ label: String, _ milliunits: Int?) -> Answer {
            guard let milliunits else { return Answer(yes: yes, label: label, dose: "--", isOffered: false) }
            let over = milliunits > facts.dialMaxMilliunits
            return Answer(yes: yes, label: label, dose: over ? "Over limit" : units(milliunits), isOffered: !over)
        }
        switch question {
        case .staleReading(let include, let without):
            return [answer(true, "Include", include), answer(false, none, without)]
        case .correction(let above, let with, let without):
            return [
                answer(true, above ? "Corrected" : "Reduced", with),
                answer(false, above ? none : "Not reduced", without)
            ]
        }
    }

    // MARK: The confirm

    /// What the dose is made of, on one line; `nil` for one entered in units.
    public static func split(_ armed: ArmedDose, _ facts: ClientFacts) -> String? {
        if let extended = armed.extended {
            return "\(units(extended.nowMilliunits)) now · \(units(extended.laterMilliunits)) over "
                + formatDuration(Double(extended.durationSeconds))
        }
        if case .units = armed.amount { return nil }
        let correction = armed.correctionMilliunits ?? 0
        let food = "\(units(max(0, armed.milliunits - correction))) food"
        if armed.declineCorrection {
            let target = facts.status?.payload.calculator?.value.targetMgdl ?? 0
            return food + ((armed.glucoseMgdl ?? target) < target ? " · not reduced" : " · no correction")
        }
        // A correction that rounds away is none.
        guard abs(correction) >= 5 else { return food + " · no correction" }
        return correction > 0
            ? "\(food) + \(units(correction)) correction" : "\(food) − \(units(-correction)) reduction"
    }

    // MARK: The unknown outcome's review

    public static func review(_ stage: OutcomeReview.Stage) -> String? {
        switch stage {
        case .reading: return "Reading the pump"
        case .shown: return nil
        case .none(let problem): return BolusWords.problem(problem)
        case .clearing: return "Clearing"
        case .answered(.cleared): return "Cleared. You can bolus again. The outcome stays unknown."
        case .answered(.stale): return "The pump's reading is no longer fresh. Read it again."
        case .answered(.refused): return "This watch can't clear it. Clear it in faBolus on the iPhone."
        case .noAnswer: return "No answer from the iPhone."
        }
    }
}
