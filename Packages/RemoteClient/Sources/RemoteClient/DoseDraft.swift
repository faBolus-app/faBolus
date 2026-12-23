import RemoteProtocol
import faBolusCore

/// A bolus being entered. The dose it shows is a preview by the phone's own calculator from what the phone last
/// sent; the phone works it out again from fresh reads and refuses one that differs.
public struct DoseDraft: Sendable, Hashable {
    public enum Mode: Sendable, Hashable { case carbs, units }

    /// Something the user has to answer before the dose can be confirmed, with both doses in milliunits.
    public enum Question: Sendable, Hashable {
        /// The reading is old: include it in the correction, or no correction.
        case staleReading(include: Int?, without: Int?)
        /// Above target: add the correction, or carbs only. Below it: reduce the dose, or don't.
        case correction(above: Bool, with: Int, without: Int)
    }

    /// Why the calculator gives no dose now.
    public enum CalculatorProblem: Sendable, Hashable {
        /// The pump's settings or IOB haven't arrived fresh.
        case waiting
        /// Carbs were turned on or off on the pump after the food was entered as the other kind: it's entered
        /// again, never read as the new kind.
        case enterFoodAgain
        /// The reading is outside 20–600 mg/dL, which the phone refuses a calculated dose from.
        case glucoseTooLow, glucoseTooHigh
        /// The pump's settings can't be used (its own calculator would refuse them).
        case settingsUnusable
    }

    public private(set) var mode: Mode
    public private(set) var unitsMilliunits = 0
    public private(set) var carbsGrams = 0
    /// The food's insulin while carbs are off on the pump, kept apart from the grams so neither is read as the
    /// other.
    public private(set) var foodMilliunits = 0
    /// The answers to the questions, for this attempt only: any change to the entry forgets them.
    public private(set) var includeStale: Bool?
    public private(set) var acceptCorrection: Bool?
    /// The readings the two questions were answered for. Each answer holds for its reading alone.
    private var staleAnsweredFor: Timed<RemoteProtocol.GlucoseReading>?
    private var answeredMgdl: Int?

    public init(config: WatchConfig?) { mode = config?.defaultBolusMode == .units ? .units : .carbs }

    // MARK: Entry

    private mutating func forgetAnswers() {
        includeStale = nil
        staleAnsweredFor = nil
        acceptCorrection = nil
        answeredMgdl = nil
    }

    /// Asks its questions again, for a user who goes back from the dose they led to.
    public mutating func askAgain() { forgetAnswers() }

    public mutating func setMode(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        forgetAnswers()
    }

    /// Units typed or stepped, held to the dial and rounded down to the pump's step.
    public mutating func setUnits(_ milliunits: Int, _ facts: ClientFacts) {
        unitsMilliunits = Self.held(milliunits, facts)
        forgetAnswers()
    }

    /// The food: grams, or milliunits with carbs off. Entering one kind clears the other. Tia mode makes an even
    /// amount of grams odd.
    public mutating func setFood(_ amount: Int, _ facts: ClientFacts) {
        if facts.carbsOff {
            carbsGrams = 0
            foodMilliunits = Self.held(amount, facts)
        } else {
            foodMilliunits = 0
            let grams = min(max(0, amount), ClientFacts.maxCarbsGrams)
            carbsGrams = facts.config?.oddRule?.apply(grams, max: ClientFacts.maxCarbsGrams) ?? grams
        }
        forgetAnswers()
    }

    /// One step up or down of what's being entered.
    public mutating func step(up: Bool, _ facts: ClientFacts) {
        guard let config = facts.config else { return }
        let sign = up ? 1 : -1
        switch mode {
        case .units: setUnits(unitsMilliunits + sign * config.unitsStepMilliunits, facts)
        case .carbs where facts.carbsOff: setFood(foodMilliunits + sign * config.unitsStepMilliunits, facts)
        case .carbs:
            if let odd = config.oddRule {
                setFood(
                    odd.step(from: carbsGrams, by: config.carbStepGrams, up: up, max: ClientFacts.maxCarbsGrams), facts)
            } else {
                setFood(carbsGrams + sign * config.carbStepGrams, facts)
            }
        }
    }

    /// Starts from an alert's suggestion, for the user to change and confirm as any other. Only the kind the pump
    /// takes now and only within the dial; otherwise the entry stays empty.
    public mutating func prefill(_ alert: AlertItem, _ facts: ClientFacts) {
        if facts.carbsOff {
            guard let food = alert.prefillFoodMilliunits, food > 0, food <= facts.dialMaxMilliunits else { return }
            setFood(food, facts)
        } else {
            guard let carbs = alert.prefillCarbs, carbs > 0, carbs <= ClientFacts.maxCarbsGrams else { return }
            setFood(carbs, facts)
        }
        mode = .carbs
    }

    private static func held(_ milliunits: Int, _ facts: ClientFacts) -> Int {
        let held = min(max(0, milliunits), facts.dialMaxMilliunits)
        return held - held % ClientFacts.stepMilliunits
    }

    // MARK: The calculation

    /// The food as the pump takes it now.
    private func food(_ facts: ClientFacts) -> CalculatorFood {
        facts.carbsOff ? .insulin(units: Double(foodMilliunits) / 1000) : .carbs(grams: Double(carbsGrams))
    }

    /// The reading a dose would correct from before the correction question: a fresh one, or a stale one the user
    /// chose to include while it may still be. One the pump cautions against never corrects.
    private func offeredGlucose(_ facts: ClientFacts) -> Int? {
        guard let reading = facts.glucose?.value, reading.caution == nil else { return nil }
        guard facts.glucoseIsStale else { return reading.mgdl }
        return staleAnswer(facts) == true && facts.staleReadingIncludable ? reading.mgdl : nil
    }

    /// The user's answer about the old reading shown now; `nil` when they haven't been asked about this one.
    private func staleAnswer(_ facts: ClientFacts) -> Bool? {
        guard let reading = facts.glucose, reading.at == staleAnsweredFor?.at,
            reading.value.mgdl == staleAnsweredFor?.value.mgdl
        else { return nil }
        return includeStale
    }

    /// The user declined to correct from the reading shown now. Never under 70, where the reduction applies.
    private func declines(_ facts: ClientFacts) -> Bool {
        guard acceptCorrection == false, let mgdl = offeredGlucose(facts) else { return false }
        return mgdl == answeredMgdl && mgdl >= CalculatorMessage.lowGlucoseMgdl
    }

    public func problem(_ facts: ClientFacts) -> CalculatorProblem? {
        guard mode == .carbs else { return nil }
        if facts.carbsOff ? carbsGrams > 0 : foodMilliunits > 0 { return .enterFoodAgain }
        guard facts.calculator != nil else { return .waiting }
        if let mgdl = offeredGlucose(facts), !CalculatorGlucose.isValid(mgdl: mgdl) {
            return mgdl < CalculatorGlucose.minimum ? .glucoseTooLow : .glucoseTooHigh
        }
        return calculate(from: offeredGlucose(facts), facts) == nil ? .settingsUnusable : nil
    }

    /// The calculator's result correcting from `mgdl` (nil: no correction).
    private func calculate(from mgdl: Int?, _ facts: ClientFacts) -> BolusMath.Result? {
        guard let (settings, iob) = facts.calculator else { return nil }
        let profile = BolusMath.Profile(
            carbRatioGramsPerUnit: Double(settings.carbRatioMilligramsPerUnit) / 1000,
            isfMgdlPerUnit: settings.correctionFactor, targetBgMgdl: settings.targetMgdl,
            iobUnits: Double(iob) / 1000)
        let result: BolusMath.Result
        switch food(facts) {
        case .carbs(let grams):
            // A ratio of 0 can't size carbs; with none entered it isn't used, and the phone sizes a correction.
            result = BolusMath.estimate(carbsGrams: grams > 0 ? grams : nil, bgMgdl: mgdl, profile: profile)
        case .insulin(let units):
            result = BolusMath.estimate(foodUnits: units > 0 ? units : nil, bgMgdl: mgdl, profile: profile)
        }
        return result.sanityFailed ? nil : result
    }

    private func estimate(from mgdl: Int?, _ facts: ClientFacts) -> Int? {
        calculate(from: mgdl, facts).map {
            Int(
                (BolusVolume.roundedDown($0.totalUnits, step: Double(ClientFacts.stepMilliunits) / 1000) * 1000)
                    .rounded())
        }
    }

    /// The dose as entered, milliunits; `nil` when the calculator gives none.
    public func dose(_ facts: ClientFacts) -> Int? {
        guard mode == .carbs else { return unitsMilliunits }
        guard problem(facts) == nil else { return nil }
        return estimate(from: declines(facts) ? nil : offeredGlucose(facts), facts)
    }

    /// The correction question's two doses, or `nil` when correcting doesn't change the dose to another dose.
    private func correctionDoses(_ facts: ClientFacts) -> (with: Int, without: Int)? {
        guard mode == .carbs, problem(facts) == nil, !facts.glucoseIsStale, let mgdl = offeredGlucose(facts),
            mgdl >= CalculatorMessage.lowGlucoseMgdl, let with = estimate(from: mgdl, facts),
            let without = estimate(from: nil, facts), with != without,
            with >= ClientFacts.stepMilliunits, without >= ClientFacts.stepMilliunits,
            min(with, without) <= facts.dialMaxMilliunits
        else { return nil }
        return (with, without)
    }

    private func isAboveTarget(_ facts: ClientFacts) -> Bool {
        guard let mgdl = facts.glucose?.value.mgdl, let target = facts.payload?.calculator?.value.targetMgdl else {
            return false
        }
        return mgdl > target
    }

    /// The next question to answer before this dose can be confirmed. With the phone's Auto-accept corrections on,
    /// the correction is taken and not asked about.
    public func question(_ facts: ClientFacts) -> Question? {
        guard mode == .carbs, problem(facts) == nil else { return nil }
        if facts.staleReadingIncludable, staleAnswer(facts) == nil {
            return .staleReading(
                include: estimate(from: facts.glucose?.value.mgdl, facts), without: estimate(from: nil, facts))
        }
        guard facts.config?.autoAcceptCorrection != true, let doses = correctionDoses(facts),
            acceptCorrection == nil || answeredMgdl != offeredGlucose(facts)
        else { return nil }
        return .correction(above: isAboveTarget(facts), with: doses.with, without: doses.without)
    }

    /// Answers `question`, the one that was shown; false when another is due now, so an answer never lands on a
    /// question the user didn't see.
    public mutating func answer(_ question: Question, yes: Bool, _ facts: ClientFacts) -> Bool {
        guard self.question(facts) == question else { return false }
        switch question {
        case .staleReading:
            includeStale = yes
            staleAnsweredFor = facts.glucose
        case .correction:
            acceptCorrection = yes
            answeredMgdl = offeredGlucose(facts)
        }
        return true
    }

    /// Why the dose is what it is, in the phone's words, or that there's no correction in it and why.
    public func message(_ facts: ClientFacts) -> String? {
        guard mode == .carbs, problem(facts) == nil else { return nil }
        let without = facts.carbsOff ? "no correction" : "carbs only"
        guard let reading = facts.glucose?.value else { return "No CGM reading: \(without)." }
        if let caution = reading.caution { return "\(Self.words(caution)): \(without)." }
        if facts.glucoseIsStale {
            if !facts.staleReadingIncludable { return "The CGM reading is too old to correct from: \(without)." }
            return staleAnswer(facts) == false ? "The old CGM reading is left out: \(without)." : nil
        }
        if let doses = correctionDoses(facts), facts.config?.autoAcceptCorrection == true {
            return doses.with > doses.without
                ? "Correction added, as set on the phone." : "Bolus reduced, as set on the phone."
        }
        let used = declines(facts) ? nil : reading.mgdl
        guard let (settings, iob) = facts.calculator, let result = calculate(from: used, facts) else { return nil }
        return CalculatorMessage.of(
            result, food: food(facts), glucoseMgdl: used, targetMgdl: settings.targetMgdl,
            isfMgdlPerUnit: settings.correctionFactor, iobUnits: Double(iob) / 1000)?.text
    }

    static func words(_ caution: GlucoseCautionToken) -> String {
        switch caution {
        case .low: return "The CGM reads below its range, so check your BG"
        case .high: return "The CGM reads above its range, so check your BG"
        case .sensor: return "The CGM isn't ready"
        case .checkBG: return "The CGM says to check your BG"
        case .autoFillOff: return "The pump doesn't fill in its CGM reading"
        case .notRead: return "The CGM's state isn't checked yet"
        case .notReported: return "The CGM's state isn't checked"
        }
    }

    /// The dose can be confirmed now: every question answered, and an amount the pump takes within the limits.
    public func isReady(_ facts: ClientFacts) -> Bool {
        guard question(facts) == nil, let dose = dose(facts) else { return false }
        return (ClientFacts.stepMilliunits...max(ClientFacts.stepMilliunits, facts.dialMaxMilliunits)).contains(dose)
    }

    public func isOverLimit(_ facts: ClientFacts) -> Bool { (dose(facts) ?? 0) > facts.dialMaxMilliunits }

    // MARK: Confirming

    /// The dose to confirm, fixed as it is now; `nil` when it isn't ready.
    public func arm(_ facts: ClientFacts, confirmed: [ConfirmationToken] = []) -> ArmedDose? {
        guard isReady(facts), let dose = dose(facts) else { return nil }
        guard mode == .carbs else {
            return ArmedDose(
                draft: self, armedAt: facts.now, milliunits: dose, amount: .units(milliunits: dose),
                foodShareMilliunits: dose, confirmed: confirmed)
        }
        let offered = offeredGlucose(facts)
        let declined = declines(facts)
        // The dose less the calculator's correction, so the parts add up to the dose with the rounding in the
        // food's, as on the phone's review.
        let correction = calculate(from: declined ? nil : offered, facts).map {
            Int((($0.totalUnits - $0.fromCarbs) * 1000).rounded())
        }
        return ArmedDose(
            draft: self, armedAt: facts.now, milliunits: dose,
            amount: facts.carbsOff
                ? .insulinCalculator(foodMilliunits: foodMilliunits, estimateMilliunits: dose)
                : .calculator(carbsGrams: carbsGrams, estimateMilliunits: dose),
            glucoseMgdl: offered, includeStale: offered != nil && facts.glucoseIsStale,
            declineCorrection: declined, correctionMilliunits: offered == nil || declined ? nil : correction,
            foodShareMilliunits: (facts.carbsOff ? foodMilliunits : carbsGrams) > 0
                ? correction.map { max(0, dose - $0) } : nil,
            confirmed: confirmed)
    }
}

extension WatchConfig {
    /// Tia mode's rule; `nil` while it's off.
    var oddRule: OddCarbs? {
        switch oddCarbs {
        case .down: return OddCarbs(rounding: .down)
        case .up: return OddCarbs(rounding: .up)
        case nil: return nil
        }
    }
}
