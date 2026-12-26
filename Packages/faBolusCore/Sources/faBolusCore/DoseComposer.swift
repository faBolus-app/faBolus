import Foundation

/// The one dose path. The phone's bolus screen and every remote reach the pump through it, so each dose
/// check lives here once: the access policy, the pump's link, cartridge and bounds, the optional remote
/// size limit, the calculator inputs, glucose freshness, and the remote-request checks.
///
/// Pure over its inputs: it never reads the pump, a clock or a setting itself. The caller refreshes the
/// calculator inputs and glucose before composing, merges glucose with `GlucoseArbiter`, and passes the
/// result in a `DoseContext`. The composed `DoseRequest` then goes to the ledger, which owns one bolus at a
/// time and the unknown-outcome block, and on to TandemKit's write policy and signed messages.
public enum DoseComposer {
    /// The most a remote's estimate and the phone's recompute may differ, and the most the phone's own
    /// dose may move after the screen computed it, before the user is asked again. Two pump steps: it
    /// catches real drift and ignores rounding.
    public static let mismatchLimitUnits = 0.10

    /// Floating-point slack on `mismatchLimitUnits`, so two doses exactly 0.10 U apart compare equal to
    /// the limit.
    static let mismatchSlack = 1e-9

    static func differs(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) > mismatchLimitUnits + mismatchSlack
    }
}

/// Everything a dose decision is made from, captured by the caller at one moment.
public struct DoseContext: Sendable {
    /// The pump's state, with glucose already merged from any backup source (`GlucoseArbiter.merge`).
    public var pump: PumpState
    public var access: AccessPolicy.AccessContext
    /// Why the ledger won't start a new bolus, if it won't (`DurableBolusLedger`). The ledger refuses
    /// again when the request is recorded; this lets the composer say so before asking the user anything.
    public var bolusBlock: BolusBlock?
    /// An extended bolus is being delivered (`RemoteBolusLedger.extendedInFlight`). A second one isn't offered or
    /// composed while one runs; a bolus all now may still go during its later part.
    public var extendedBolusRunning: Bool = false
    /// When the caller asked the pump for fresh calculator inputs for this attempt. A reading received
    /// before it wasn't read for this attempt, so it doesn't count as verified, even inside its window.
    public var inputsRequestedAt: Date
    /// When the most recent bolus from any surface was sent to the pump, by this phone's clock. A remote
    /// request composed before it was built on the state before that bolus.
    public var lastDeliveryAt: Date?
    /// Who sent that bolus (its ledger peer ID): a remote's own last bolus is one it knew of.
    public var lastDeliveryPeerId: String?
    /// The user's optional remote bolus size limit, units. Off when `nil`; a value that isn't a positive
    /// number refuses every remote dose. Never applied to the phone.
    public var remoteSizeLimitUnits: Double?
    /// Tia mode (`OddCarbs`): a carb amount that isn't zero or odd is refused, from every surface. Off when
    /// `nil`.
    public var oddCarbs: OddCarbs?
    /// The windows glucose and the calculator inputs are judged on: the same ones the pump session uses
    /// to decide what it shows, so the screen and the dose can't disagree.
    public var freshness: FreshnessThresholds
    public var now: Date

    public init(
        pump: PumpState, access: AccessPolicy.AccessContext, bolusBlock: BolusBlock?,
        inputsRequestedAt: Date, lastDeliveryAt: Date?, lastDeliveryPeerId: String? = nil,
        remoteSizeLimitUnits: Double?, oddCarbs: OddCarbs? = nil, freshness: FreshnessThresholds, now: Date,
        extendedBolusRunning: Bool = false
    ) {
        self.extendedBolusRunning = extendedBolusRunning
        self.pump = pump
        self.access = access
        self.bolusBlock = bolusBlock
        self.inputsRequestedAt = inputsRequestedAt
        self.lastDeliveryAt = lastDeliveryAt
        self.lastDeliveryPeerId = lastDeliveryPeerId
        self.remoteSizeLimitUnits = remoteSizeLimitUnits
        self.oddCarbs = oddCarbs
        self.freshness = freshness
        self.now = now
    }

    /// The pump's max bolus when it has been read, else `nil`, and the pump enforces it. The last
    /// reading is used whatever its age: the max changes only when the user edits it on the pump.
    public var pumpMaxBolusUnits: Double? {
        guard let max = pump.bolusCalculator?.value.maxBolusUnits, max.isFinite, max > 0 else { return nil }
        return max
    }
}

/// The pump's calculator inputs as the dose path sees them: the last usable readings, and whether each
/// was read fresh for this attempt.
public struct CalculatorInputs: Sendable, Equatable {
    /// The last usable calculator settings, or `nil` when the pump hasn't reported any.
    public var settings: Observed<BolusCalculatorSettings>?
    /// The last IOB reading, or `nil` when there is none.
    public var insulinOnBoard: Observed<Double>?
    /// The settings were received for this attempt and are inside their window.
    public var settingsVerified: Bool
    /// The IOB was received for this attempt, is inside its window, and agrees with the calculator
    /// reply's own IOB. Without that IOB to compare against, it isn't verified.
    public var insulinOnBoardVerified: Bool
    /// The IOB reading and the calculator reply's own IOB differ by more than one pump step. Right after
    /// a bolus the IOB reading can still be low, so neither is trusted: IOB isn't verified, and a dose is
    /// sized from the larger of the two, which never subtracts less insulin than either implies.
    public var insulinOnBoardReadingsDisagree: Bool
    /// The pump's step, which a calculated dose is rounded down to.
    public var stepUnits: Double

    /// One pump step: two IOB readings closer than this agree.
    static let insulinOnBoardAgreementUnits = BolusVolume.stepUnits

    /// The IOB the calculator subtracts, and the one a dose carries to the pump: the reading, or the
    /// larger of the two when they disagree. `nil` when there is no IOB reading.
    public var calculatorInsulinOnBoardUnits: Double? {
        guard let reading = insulinOnBoard?.value else { return nil }
        guard insulinOnBoardReadingsDisagree, let reported = settings?.value.insulinOnBoardUnits else {
            return reading
        }
        return max(reading, reported)
    }

    /// When the reading that gave `calculatorInsulinOnBoardUnits` was received: the IOB reading's, or the
    /// calculator reply's when the two disagree and it is the larger (of two equal, the newer). `nil` with no IOB
    /// reading.
    public var calculatorInsulinOnBoardReadAt: Date? {
        guard let reading = insulinOnBoard else { return nil }
        guard insulinOnBoardReadingsDisagree, let settings, let reported = settings.value.insulinOnBoardUnits else {
            return reading.receivedAt
        }
        if reported > reading.value { return settings.receivedAt }
        if reported < reading.value { return reading.receivedAt }
        return max(reading.receivedAt, settings.receivedAt)
    }

    public var isVerified: Bool { settingsVerified && insulinOnBoardVerified }
    /// Both inputs have been read at some point, so a dose can be sized from real pump values.
    public var isAvailable: Bool { settings != nil && insulinOnBoard != nil }

    public init(context: DoseContext) {
        let pump = context.pump
        stepUnits = pump.capabilities.bolusStepUnits
        settings = pump.bolusCalculator.flatMap { $0.value.isUsable ? $0 : nil }
        insulinOnBoard = pump.insulinOnBoard.flatMap { $0.value.isFinite ? $0 : nil }
        if let reading = insulinOnBoard?.value, let reported = settings?.value.insulinOnBoardUnits,
            reported.isFinite
        {
            insulinOnBoardReadingsDisagree =
                abs(reading - reported) > Self.insulinOnBoardAgreementUnits + DoseComposer.mismatchSlack
        } else {
            insulinOnBoardReadingsDisagree = false
        }
        settingsVerified =
            settings.map {
                Self.readForAttempt($0, window: context.freshness.therapyStaleAfter, context: context)
            } ?? false
        let crossChecked = settings?.value.insulinOnBoardUnits?.isFinite == true
        insulinOnBoardVerified =
            crossChecked && !insulinOnBoardReadingsDisagree
            && (insulinOnBoard.map {
                Self.readForAttempt($0, window: context.freshness.insulinOnBoardStaleAfter, context: context)
            } ?? false)
    }

    private static func readForAttempt<T>(_ reading: Observed<T>, window: TimeInterval, context: DoseContext)
        -> Bool
    {
        reading.receivedAt >= context.inputsRequestedAt && !reading.isStale(after: window, now: context.now)
    }

    /// The pump calculator's result for these inputs, or `nil` when either input has never been read.
    func calculate(_ food: CalculatorFood, glucoseMgdl: Int?) -> BolusMath.Result? {
        guard let settings = settings?.value, let iob = calculatorInsulinOnBoardUnits else { return nil }
        let profile = BolusMath.Profile(
            carbRatioGramsPerUnit: settings.carbRatio, isfMgdlPerUnit: settings.correctionFactor,
            targetBgMgdl: settings.targetMgdl, iobUnits: iob)
        switch food {
        case .carbs(let grams):
            return BolusMath.estimate(carbsGrams: grams > 0 ? grams : nil, bgMgdl: glucoseMgdl, profile: profile)
        case .insulin(let units):
            return BolusMath.estimate(foodUnits: units > 0 ? units : nil, bgMgdl: glucoseMgdl, profile: profile)
        }
    }

    /// What the calculation was made from and what it gave, to keep with the bolus. The correction is after active
    /// insulin, so with the food's units it is the suggested dose before rounding down. `nil` when none was made.
    func record(
        _ food: CalculatorFood, glucoseMgdl: Int?, typed: Bool, overridden: Bool, correctionDeclined: Bool
    ) -> BolusCalculation? {
        guard let settings = settings?.value, let result = calculate(food, glucoseMgdl: glucoseMgdl),
            !result.sanityFailed
        else { return nil }
        return BolusCalculation(
            glucose: glucoseMgdl, insulinOnBoard: calculatorInsulinOnBoardUnits,
            carbRatio: food.isInsulin || settings.carbsOff ? nil : settings.carbRatio,
            correctionFactor: settings.correctionFactor, targetMgdl: settings.targetMgdl, foodUnits: result.fromCarbs,
            correctionUnits: result.totalUnits - result.fromCarbs, overridden: overridden,
            correctionDeclined: correctionDeclined, glucoseTyped: glucoseMgdl.map { _ in typed })
    }

    /// The food part of the calculation for these inputs, capped at `units`, when that calculation rounded
    /// down to the pump's step is exactly `units`. Otherwise the dose isn't the calculator's, and there's
    /// no part.
    func carbPart(of units: Double, food: CalculatorFood, glucoseMgdl: Int?) -> Double? {
        guard food.amount > 0, let result = calculate(food, glucoseMgdl: glucoseMgdl), !result.sanityFailed,
            abs(BolusVolume.roundedDown(result.totalUnits, step: stepUnits) - units) <= DoseComposer.mismatchSlack
        else { return nil }
        return min(result.fromCarbs, units)
    }

    /// The food's share of `units`, for the review's split and an extended bolus: the dose less the
    /// calculator's correction, so the shares add up to the dose with the rounding down in the food's, and a
    /// correction always goes now. `nil` when the dose isn't the calculator's own.
    func foodShare(of units: Double, food: CalculatorFood, glucoseMgdl: Int?) -> Double? {
        guard carbPart(of: units, food: food, glucoseMgdl: glucoseMgdl) != nil,
            let result = calculate(food, glucoseMgdl: glucoseMgdl)
        else { return nil }
        return max(0, units - (result.totalUnits - result.fromCarbs))
    }

    /// The food's insulin an extended bolus may spread from `units`: the food share when the dose is the
    /// calculator's own, else at most what the calculator gives the food (a dose edited up adds the user's own
    /// insulin, which goes now), and none for a correction alone. The phone and a remote spread by this one rule.
    func extendableFood(of units: Double, food: CalculatorFood, glucoseMgdl: Int?) -> Double {
        guard food.amount > 0 else { return 0 }
        return min(
            units,
            foodShare(of: units, food: food, glucoseMgdl: glucoseMgdl)
                ?? calculate(food, glucoseMgdl: glucoseMgdl)?.fromCarbs ?? 0)
    }

    /// The calculated dose rounded down to the pump's step, or `nil` when it can't be sized.
    func units(_ food: CalculatorFood, glucoseMgdl: Int?) -> Double? {
        guard let result = calculate(food, glucoseMgdl: glucoseMgdl), !result.sanityFailed else { return nil }
        return BolusVolume.roundedDown(result.totalUnits, step: stepUnits)
    }

    /// Whether the pump's carbs setting, as last read, takes `food` as entered: grams with carbs on, units
    /// with carbs off. Nothing entered fits either. `nil` when the settings haven't been read.
    func takes(_ food: CalculatorFood) -> Bool? {
        guard let settings = settings?.value else { return nil }
        guard food.amount > 0 else { return true }
        return food.isInsulin == settings.carbsOff
    }
}

/// The calculator's food entry: grams of carbs, or, with carbs off on the pump, insulin units. Zero is a
/// correction only.
public enum CalculatorFood: Sendable, Hashable {
    case carbs(grams: Double)
    case insulin(units: Double)

    public var amount: Double {
        switch self {
        case .carbs(let grams): grams
        case .insulin(let units): units
        }
    }

    /// The carbs that go with the bolus: none with carbs off.
    public var carbsGrams: Double {
        if case .carbs(let grams) = self { grams } else { 0 }
    }

    public var isInsulin: Bool {
        if case .insulin = self { true } else { false }
    }

    /// The same entry with a finite, non-negative amount.
    var sanitized: CalculatorFood {
        switch self {
        case .carbs(let grams): .carbs(grams: grams.isFinite ? max(0, grams) : 0)
        case .insulin(let units): .insulin(units: units.isFinite ? max(0, units) : 0)
        }
    }
}

/// What the bolus screen shows while the user enters carbs and glucose.
public struct DoseRecommendation: Sendable, Equatable {
    /// Rounded down to the pump's step. Zero when no dose can be sized.
    public var units: Double
    /// The pump calculator's breakdown, or `nil` when the calculator inputs have never been read.
    public var calculation: BolusMath.Result?
    public var inputs: CalculatorInputs
    /// The glucose the recommendation was asked for.
    public var glucoseMgdl: Int?
    /// The food entry it was asked for.
    public var food: CalculatorFood = .carbs(grams: 0)
    /// The carbs it was asked for, grams: none with carbs off.
    public var carbsGrams: Double { food.carbsGrams }
    /// The pump's carbs setting, as last read, doesn't take this entry (grams with carbs off, or units
    /// with carbs on), so no dose is sized from it.
    public var foodNotTaken: Bool { inputs.takes(food) == false }

    /// A number may be shown only when it comes from real pump readings. Before the pump has reported its
    /// settings and IOB there is nothing to size a dose from, so the screen waits instead.
    public var displaysNumericDose: Bool { !foodNotTaken && calculation.map { !$0.sanityFailed } ?? false }

    /// The pump's settings have been read but its calculator can't use them (no correction factor, or a
    /// target outside 40–400 mg/dL, with a glucose to correct from), so no dose is sized.
    public var settingsUnusable: Bool { calculation?.sanityFailed == true }

    /// The calculator ignores a glucose outside 20–600 mg/dL, so the number above has no correction for
    /// it. A typed one is refused at delivery (`DoseRefusal.invalidGlucose`); the screen says so rather
    /// than present the number as a correction.
    public var glucoseIsValid: Bool { glucoseMgdl.map { CalculatorGlucose.isValid(mgdl: $0) } ?? true }
}

extension DoseComposer {
    /// The recommendation for the bolus screen, from the last-known inputs whether or not they are
    /// verified. `inputs` says which are verified; delivery asks again when they aren't.
    public static func recommend(carbsGrams: Double, glucoseMgdl: Int?, context: DoseContext) -> DoseRecommendation {
        recommend(.carbs(grams: carbsGrams), glucoseMgdl: glucoseMgdl, context: context)
    }

    public static func recommend(_ food: CalculatorFood, glucoseMgdl: Int?, context: DoseContext)
        -> DoseRecommendation
    {
        let inputs = CalculatorInputs(context: context)
        let food = food.sanitized
        let calculation = inputs.calculate(food, glucoseMgdl: glucoseMgdl)
        let sized = calculation.map { !$0.sanityFailed } == true && inputs.takes(food) != false
        let units = sized ? calculation.map { BolusVolume.roundedDown($0.totalUnits, step: inputs.stepUnits) } ?? 0 : 0
        return DoseRecommendation(
            units: units, calculation: calculation, inputs: inputs, glucoseMgdl: glucoseMgdl, food: food)
    }
}

/// A dose ready for the ledger. Its amount and inputs are fixed: the number checked is the number sent.
public struct ComposedDose: Sendable, Equatable {
    /// For the ledger. A remote request keeps the carbs and glucose the remote sent, so a resent message
    /// is recognized as the same request even after the phone's own inputs have moved.
    public let request: DoseRequest
    /// The IOB the calculator subtracted, which a carb bolus carries to the pump with its carbs. `nil` for a
    /// dose entered in units.
    public let calculatorIOBUnits: Double?
    /// The glucose the phone's calculation corrected from, recorded with the bolus. `nil` when the dose
    /// has no correction.
    public let correctionGlucoseMgdl: Int?
    /// The part of the dose that covers the carbs, when the dose is exactly the calculator's own; never more
    /// than the dose, because below target a negative correction takes the dose under the carbs' share. The
    /// pump is told how much was for food and how much was a correction. `nil` for a dose entered in units or
    /// changed from the calculator's, which is sent as all food.
    public let calculatorCarbUnits: Double?
    /// The correction used a stale reading the user chose to include.
    public let usedIncludedStaleGlucose: Bool
    public let notices: [DoseNotice]
    /// The carbs' share of the dose when the dose is exactly the calculator's: the dose less the
    /// calculator's correction, so with it the review shows the split, the correction being the rest of the
    /// dose (less than nothing when a low or below-target glucose reduced it) and the rounding down in the
    /// food's share. `nil` otherwise. Shown only.
    public var calculatorFoodUnits: Double? = nil
    /// The food's insulin an extended bolus may spread: dialed units with no calculator, else the calculator's
    /// food share, never a correction (`composePhone`). `nil` for a dose not composed on the phone, which isn't
    /// offered one.
    public var extendableFoodUnits: Double? = nil
    /// When the pump reading that gave `calculatorIOBUnits` was received, by the phone's clock. The session
    /// uses it to allow for what a running extended bolus has delivered since. `nil` when not known.
    public var calculatorIOBReadAt: Date? = nil
    /// What the calculator used, kept with the bolus on this phone. Nothing the pump is sent is made from it.
    public var calculation: BolusCalculation? = nil

    public var units: Double { request.totalUnits }
}

/// Something the user should see before delivering. A notice never changes or blocks the dose.
public enum DoseNotice: Sendable, Equatable {
    /// The cartridge state wasn't read. The bolus is allowed; the pump refuses without a cartridge.
    case cartridgeStateUnknown
    /// More than the pump's calculator suggested while glucose is above target (`StackingGuard`).
    case stacking(StackingGuard.Disclosure)
    /// At the pump's own max bolus.
    case atPumpMax(StackingGuard.Disclosure)
    /// A carb dose more than 0.10 U from the calculator's suggestion. The carbs are still recorded.
    case differsFromCalculator(deliveredUnits: Double, suggestedUnits: Double)
    /// Why the calculator's dose is what it is: a low glucose, a reduction, or IOB.
    case calculator(CalculatorMessage)
}

/// Why a dose was refused. Nothing was recorded or sent.
public enum DoseRefusal: Sendable, Equatable {
    /// Access, the pump link, a bolus in flight, the cartridge, or the pump's own bounds.
    case unavailable(BolusBlockReason)
    /// The ledger won't start a new bolus: an unknown outcome or a storage problem.
    case blocked(BolusBlock)
    /// A remote request without a send time, or older than the freshness limit.
    case requestTooOld
    /// A remote request composed before the last bolus was sent.
    case supersededByDelivery
    /// The same remote's same dose was delivered moments ago under another request ID: most likely a
    /// resend after the remote missed the outcome.
    case recentlyDelivered
    /// A remote request that names the phone's own surface or peer.
    case notARemote
    /// A remote request named neither units nor carbs.
    case noDoseSpecified
    /// An extended bolus the pump doesn't take, or whose split or duration it doesn't.
    case extendedBolus(ExtendedBolus.Refusal)
    /// An amount, carb count or estimate that isn't a usable number.
    case invalidAmount
    /// A remote request ID already recorded for a different dose.
    case requestIdReused
    /// A remote carb request without the remote's own estimate, so the mismatch check can't run.
    case missingEstimate
    /// The pump hasn't reported its calculator settings or IOB, so no dose can be sized.
    case pumpSettingsNotRead
    /// A remote carb request whose calculator inputs weren't read fresh for this attempt.
    case pumpSettingsNotVerified
    /// The pump's calculator rejects its own settings (a target outside 40–400 mg/dL).
    case pumpSettingsUnusable
    /// Carbs were turned on or off on the pump after the dose was entered, so its food entry (grams or
    /// units) means something else now. `carbsOff` is the setting now.
    case carbEntryChanged(carbsOff: Bool)
    /// The phone's recompute differs from the remote's estimate by more than 0.10 U.
    case doseChanged(estimateUnits: Double, doseUnits: Double)
    /// A glucose outside 20–600 mg/dL (`CalculatorGlucose`), typed or from the CGM. A calculated dose is
    /// refused rather than sized without it.
    case invalidGlucose(mgdl: Int)
    /// The dose comes to zero.
    case nothingToDeliver
    /// Above the user's remote bolus size limit.
    case aboveRemoteLimit(Double)
    /// Tia mode is on and the carbs aren't an odd number of grams (a remote that predates the setting, or one
    /// that hasn't had the change yet).
    case carbsNotOdd
    /// This remote request was refused before (the ledger's `RemoteRefusal`); the same answer again.
    case refusedBefore(String)
    /// A remote dose of `units` that needs these confirmations, not all of which the request carried. The
    /// remote asks the user and sends a new request with them.
    case needsConfirmation([DoseConfirmation], units: Double)

    /// What a remote may confirm to send the dose again: none but for `needsConfirmation`.
    public var confirmationKinds: [DoseConfirmation.Kind] {
        guard case .needsConfirmation(let needed, _) = self else { return [] }
        return needed.map(\.kind)
    }

    /// The message, in the words for a pump with its own screen.
    public var userMessage: String { userMessage(.ownScreen) }

    /// The message, in `wording`'s words for the pump.
    public func userMessage(_ wording: PumpWording) -> String {
        switch self {
        case .unavailable(let reason): return reason.userMessage
        case .blocked(let block): return block.userMessage(wording)
        case .requestTooOld: return RemoteRequestFreshness.rejectionMessage
        case .supersededByDelivery:
            return "A bolus was just delivered — reopen the remote and try again."
        case .recentlyDelivered:
            return "A matching bolus was just delivered — if you meant to dose again, wait a moment and resend."
        case .notARemote: return "This request didn't come from a paired remote."
        case .noDoseSpecified: return "No dose this pump can take was specified."
        case .extendedBolus(let refusal): return Self.extendedMessage(refusal)
        case .invalidAmount: return "That amount isn't a number the pump can take."
        case .requestIdReused: return "This request doesn't match the one already received — send it again."
        case .missingEstimate: return "Missing dose estimate — reopen the remote and try again."
        case .pumpSettingsNotRead:
            return "faBolus hasn't read this pump's bolus settings and active insulin yet, so it can't size a "
                + "dose. Wait a moment for the pump to connect, then try again."
        case .pumpSettingsNotVerified:
            return "Pump settings not verified yet — open faBolus on the phone to confirm this dose."
        case .pumpSettingsUnusable:
            return "The pump's bolus calculator can't use its current settings. \(wording.checkTargetOnPump)"
        case .carbEntryChanged(let carbsOff):
            return carbsOff
                ? "Carbs are now off on the pump. Enter the food insulin in units."
                : "Carbs are now on on the pump. Enter the carbs in grams."
        case .doseChanged(let estimate, let dose):
            return String(
                format: "Dose changed since your estimate (%.2f U → %.2f U). Reopen and confirm.", estimate, dose)
        case .invalidGlucose:
            return "That glucose is outside 20–600 mg/dL, so the calculator can't use it. Re-check it before "
                + "dosing."
        case .nothingToDeliver: return "No insulin needed."
        case .aboveRemoteLimit(let limit):
            return String(format: "This dose is above your remote limit of %.2f U — lower it and try again.", limit)
        case .carbsNotOdd:
            return "Tia mode is on: carbs must be an odd number of grams. Change the carbs and try again."
        case .refusedBefore(let reason): return reason
        case .needsConfirmation(let needed, _):
            // A remote's screen is small: each in a few words. The remote's button names the dose.
            return needed.map(\.shortMessage).joined(separator: " ")
        }
    }
}

extension DoseRefusal {
    static func extendedMessage(_ refusal: ExtendedBolus.Refusal) -> String {
        switch refusal {
        case .notOffered: return "This pump doesn't take an extended bolus."
        case .extendedBolusRunning:
            return "An extended bolus is being delivered. Another can't be extended until it ends or is cancelled."
        case .tooLittleFood: return "There's too little food insulin to extend. Deliver it all now."
        case .nowShareNotAllowed: return "That split can't be delivered. Choose another share now."
        case .durationOutOfRange(let range?):
            let f = formatDuration
            return "Choose a duration from \(f(range.lowerBound)) to \(f(range.upperBound))."
        case .durationOutOfRange(nil): return "No duration fits this split. Choose another share now."
        case .splitChanged(let split):
            return "The split is now \(formatUnits(split.nowUnits)) now and \(formatUnits(split.laterUnits)) over "
                + "\(formatDuration(split.duration)). Review it again."
        }
    }
}

extension DoseComposer {
    /// The checks that come before any dose is sized: access from `surface`, the pump link, the ledger
    /// and the cartridge.
    static func availability(
        surface: AccessPolicy.Surface, context: DoseContext, watchHandlesNoScreenPump: Bool = false
    ) -> DoseRefusal? {
        availability(
            surface: surface, pump: context.pump, access: context.access, bolusBlock: context.bolusBlock,
            insulinStopped: context.pump.reportsInsulinStopped(
                within: context.freshness.pumpStatusStaleAfter, now: context.now),
            watchHandlesNoScreenPump: watchHandlesNoScreenPump)
    }

    /// Whether `surface` may start a bolus now, before any amount: the same checks a dose meets first, so a
    /// remote's button and the composer agree. `nil` when one may be attempted.
    /// - Parameters:
    ///   - insulinStopped: the pump reports all insulin stopped (`PumpState.reportsInsulinStopped`), which holds a bolus
    ///     until it's resumed. Checked last, so it never hides an unknown outcome still to be settled.
    ///   - watchHandlesNoScreenPump: the remote's app says it handles a pump with no screen of its own
    ///     (`noScreenPump` on the wire). Only a paired device (the watch, the Mac) is asked: the Live Activity is
    ///     this app's own.
    public static func availability(
        surface: AccessPolicy.Surface, pump: PumpState, access context: AccessPolicy.AccessContext,
        bolusBlock: BolusBlock?, insulinStopped: Bool, watchHandlesNoScreenPump: Bool = false
    ) -> DoseRefusal? {
        var access = AccessPolicy.evaluate(.deliverBolus, surface: surface, context: context)
        // The model the pump itself was identified as must take a dose too, whatever capabilities the
        // caller put in the access context.
        if access.allowed && !pump.capabilities.canDeliverBolus { access = .deny(.capabilityUnavailable) }
        // And a remote only where that pump takes a remote's bolus.
        if access.allowed && surface.isRemote && !pump.capabilities.offersRemoteBolus {
            access = .deny(.remoteBolusNotOffered)
        }
        // A watch app from before such a pump could be bolused from one can't follow a pump with no screen: its
        // words send the user to the pump, and it can't review or clear an unknown outcome, so a prompt would go
        // unanswerable on the watch. Such a pump takes a bolus only from a watch app that says it handles one.
        if access.allowed && surface.isPairedDevice && pump.capabilities.controls == .phoneIsDisplay
            && !watchHandlesNoScreenPump
        {
            access = .deny(.remoteBolusNotOffered)
        }
        if let reason = BolusGate.availability(
            reachable: true, linked: pump.link.isConnected, bolusInFlight: bolusBlock == .bolusInProgress,
            cartridgeReady: pump.cartridgeReadiness != .notReady, access: access)
        {
            return .unavailable(reason)
        }
        if let block = bolusBlock { return .blocked(block) }
        return insulinStopped ? .unavailable(.insulinStopped) : nil
    }

    /// The pump's bounds on a sized dose: its minimum and, when known, its max (the lower of the model's own
    /// and the one set on the pump).
    static func bounds(_ units: Double, context: DoseContext) -> DoseRefusal? {
        guard units.isFinite else { return .invalidAmount }
        guard units > 0 else { return .nothingToDeliver }
        let caps = context.pump.capabilities
        let maximum = [context.pumpMaxBolusUnits, caps.bolusMaximumUnits].compactMap { $0 }.min()
        return BolusGate.amountCheck(units, minimum: caps.bolusMinimumUnits, maximum: maximum)
            .map { .unavailable($0) }
    }

    /// Notices about the pump that apply to any dose.
    static func pumpNotices(units: Double, context: DoseContext) -> [DoseNotice] {
        var notices: [DoseNotice] = []
        if context.pump.cartridgeReadiness == .unknown { notices.append(.cartridgeStateUnknown) }
        if let max = context.pumpMaxBolusUnits {
            let disclosure = StackingGuard.maxBolusProximity(enteredUnits: units, maxBolusUnits: max)
            if disclosure.friction != .none { notices.append(.atPumpMax(disclosure)) }
        }
        return notices
    }

    /// The current reading when it is stale but may still be included in a correction: no older than
    /// `FreshnessThresholds.maxIncludableGlucoseAge`, inside 20–600 mg/dL, with a time that can be trusted.
    /// `nil` otherwise, including when the reading is fresh.
    /// The pump's caution on its reading for this attempt: its CGM state must have been read for it.
    static func glucoseCaution(_ context: DoseContext) -> PumpGlucoseCaution? {
        context.pump.glucoseCaution(cgmStateReadSince: context.inputsRequestedAt)
    }

    /// The current reading when it may correct this dose by itself.
    static func glucoseForCorrection(_ context: DoseContext) -> PumpGlucose? {
        context.pump.glucoseForCorrection(
            thresholds: context.freshness, now: context.now, cgmStateReadSince: context.inputsRequestedAt)
    }

    /// A stale reading the user may choose to include: the phone asks about one at Confirm. For the screen,
    /// a CGM state not read yet doesn't rule one out, as Confirm reads it.
    public static func mayIncludeStaleReading(_ context: DoseContext) -> Bool {
        includableStaleReading(context, allowingUnreadCGMState: true) != nil
    }

    static func includableStaleReading(_ context: DoseContext, allowingUnreadCGMState: Bool = false)
        -> Observed<PumpGlucose>?
    {
        // A reading the pump cautions against is never offered, however old.
        let caution = glucoseCaution(context)
        guard caution == nil || (allowingUnreadCGMState && caution == .cgmStateNotRead) else { return nil }
        guard let reading = context.pump.correctionReading, reading.hasValidTime,
            CalculatorGlucose.isValid(mgdl: reading.value.mgdl),
            StaleBolusPrompt.mayOfferInclude(
                glucoseMgdl: reading.value.mgdl, glucoseDate: reading.agedFrom, thresholds: context.freshness,
                now: context.now)
        else { return nil }
        return reading
    }
}

extension DoseComposer {
    /// Tia mode's refusal of a carb amount that isn't zero or a whole odd number. Food entered as insulin
    /// (carbs off) has no grams to judge, and an amount that isn't a usable number is the other checks' to
    /// refuse.
    static func oddCarbsRefusal(_ food: CalculatorFood, context: DoseContext) -> DoseRefusal? {
        guard context.oddCarbs != nil, case .carbs(let grams) = food, grams.isFinite, grams > 0 else { return nil }
        return OddCarbs.accepts(grams) ? nil : .carbsNotOdd
    }
}
