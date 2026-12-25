import Foundation
import RemoteClient
import RemoteProtocol
import faBolusCore

/// The bolus screens' words.
extension BolusWords {
    private static func dose(_ milliunits: Int) -> String { formatUnits(Double(milliunits) / 1000) }

    public static func problem(_ problem: DoseDraft.CalculatorProblem) -> String {
        switch problem {
        case .waiting: return "Waiting for the pump's settings and active insulin"
        case .enterFoodAgain: return "Carbs were turned on or off on the pump. Enter the food again."
        case .glucoseTooLow: return "Glucose is too low to calculate from. Treat the low first."
        case .glucoseTooHigh: return "Glucose is too high to calculate from. Use Units."
        case .settingsUnusable: return "The pump's settings can't be used to calculate. Use Units."
        }
    }

    /// What has to be answered before a dose, and the reading that raised it.
    public static func title(_ question: DoseDraft.Question) -> String {
        switch question {
        case .staleReading: return "Use the old reading?"
        case .correction(let above, _, _): return above ? "Add a correction?" : "Reduce the bolus?"
        }
    }

    public static func why(_ question: DoseDraft.Question, _ facts: ClientFacts) -> String? {
        guard let status = facts.status, let reading = status.payload.glucose else { return nil }
        switch question {
        case .staleReading:
            let at = facts.now.date.addingTimeInterval(-TimeInterval(status.age(reading, now: facts.now)))
            return "from \(MenuBarContent.age(at, facts.now.date)) ago"
        case .correction(let above, _, _):
            guard let target = status.payload.calculator?.value.targetMgdl else { return nil }
            return "\(above ? "above" : "below") target \(target) mg/dL"
        }
    }

    public static func block(_ block: ArmedDose.Block, noPumpScreen: Bool) -> String {
        switch block {
        case .expired: return "This was reviewed over 2 minutes ago. Go back and review it again."
        case .changed: return "Something behind this dose has changed. Go back and review it again."
        case .start(let start): return start.text(noPumpScreen: noPumpScreen)
        }
    }

    /// What the dose is made of, a line each: the food, the correction and the reading used.
    public static func parts(_ armed: ArmedDose) -> [String] {
        var out: [String] = []
        switch armed.amount {
        case .units: out.append("Units, entered by hand")
        case .calculator(let grams, _): out.append(grams > 0 ? "\(grams) g carbs" : "Correction only")
        case .insulinCalculator(let food, _): out.append(food > 0 ? "\(dose(food)) for food" : "Correction only")
        }
        if let correction = armed.correctionMilliunits, correction != 0 {
            out.append(correction > 0 ? "\(dose(correction)) correction" : "\(dose(-correction)) less")
        }
        if armed.declineCorrection { out.append("No correction") }
        if let mgdl = armed.glucoseMgdl, !armed.declineCorrection {
            out.append("From \(mgdl) mg/dL" + (armed.includeStale ? ", an old reading" : ""))
        }
        return out
    }

    /// What the phone asked, named once the user has gone on from it.
    public static func asked(_ token: ConfirmationToken) -> String {
        switch token {
        case .tooManyBoluses: return "many boluses in a short time"
        case .maxHourlyBolus: return "over the hourly maximum"
        case .bolusLimitsNotChecked: return "hourly limits not checked"
        case .lowInsulin: return "low insulin"
        }
    }

    /// The same in a line of the slim panel.
    public static func wentOn(_ tokens: [ConfirmationToken]) -> String {
        let words = tokens.map {
            switch $0 {
            case .tooManyBoluses: return "many boluses"
            case .maxHourlyBolus: return "over hourly maximum"
            case .bolusLimitsNotChecked: return "limits not checked"
            case .lowInsulin: return "low insulin"
            }
        }
        return "Going on: " + words.joined(separator: ", ")
    }

    // MARK: The unknown outcome's review

    /// What faBolus sent beside what the pump reports, a line each.
    public static func review(_ review: UnknownReviewPayload.Review, _ facts: ClientFacts) -> [String] {
        func ago(_ at: Int) -> String {
            guard let status = facts.status else { return "" }
            let at = facts.now.date.addingTimeInterval(-TimeInterval(status.age(of: at, now: facts.now)))
            return " · \(MenuBarContent.age(at, facts.now.date)) ago"
        }
        func delivered(_ name: String, _ bolus: UnknownReviewPayload.PumpBolus) -> String {
            let whole = bolus.deliveredMilliunits == bolus.requestedMilliunits
            return "\(name): \(dose(bolus.deliveredMilliunits))"
                + (whole ? "" : " of \(dose(bolus.requestedMilliunits))") + ago(bolus.at)
        }
        var out = review.outcomes.map { "Sent: \(dose($0.requestedMilliunits))\(ago($0.at))" }
        out.append(review.lastBolus.map { delivered("Pump's last bolus", $0) } ?? "Pump's last bolus: none")
        if let extended = review.lastExtended { out.append(delivered("Pump's last extended bolus", extended)) }
        out.append("Active insulin: \(dose(review.insulinOnBoardMilliunits))")
        return out
    }

    public static func problem(_ problem: UnknownReviewProblemToken) -> String {
        switch problem {
        case .checkOnPump: return "Check the pump's history for this bolus."
        case .nothingToReview: return "Nothing to clear: bolusing isn't blocked."
        case .pumpNotRead: return "The pump couldn't be read just now. Nothing was cleared."
        case .reviewOnPhone: return "Too many to list here. Review them in faBolus on the iPhone."
        case .bolusRunning: return "The pump is still running one of them. Cancel it, or wait until it ends."
        }
    }

    public static func cleared(_ result: ClearUnknownResultToken) -> String {
        switch result {
        case .cleared: return "Cleared. You can bolus again."
        case .stale: return "The pump's reading is no longer fresh. Nothing was cleared."
        case .refused: return "Nothing was cleared. Use faBolus on the iPhone."
        }
    }
}
