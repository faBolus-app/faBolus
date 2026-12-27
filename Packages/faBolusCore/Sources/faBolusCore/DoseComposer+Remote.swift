import Foundation

/// An insulin request from a paired remote, independent of the transport that carried it.
public struct RemoteDoseRequest: Sendable, Equatable {
    public enum Amount: Sendable, Equatable {
        /// Units the user dialed on the remote. Delivered as sent; the phone doesn't recompute them.
        case units(Double)
        /// The food entry (zero for a correction only) through the calculator: carbs, or insulin units with
        /// carbs off on the pump. The phone recomputes and is authoritative; `estimateUnits` is the
        /// remote's own result, which the recompute must match.
        case calculator(food: CalculatorFood, estimateUnits: Double?)

        public static func calculator(carbsGrams: Double, estimateUnits: Double?) -> Amount {
            .calculator(food: .carbs(grams: carbsGrams), estimateUnits: estimateUnits)
        }
    }

    /// The remote's own request ID, so a resent message is the same request.
    public var id: String
    /// Names the remote in the ledger (for example `"garmin"`).
    public var peerId: String
    public var surface: AccessPolicy.Surface
    /// When the remote sent it, by the remote's clock.
    public var sentAt: Date?
    /// `nil` when the message named neither units nor carbs.
    public var amount: Amount?
    /// The glucose the remote estimated from. Never a dose input: the phone corrects from its own reading,
    /// and this only has to match that reading for a stale one to be included.
    public var glucoseMgdl: Int?
    /// The user chose, for this attempt, to include a stale reading in the correction.
    public var includeStaleGlucose: Bool
    /// The confirmations the user went on from, on the remote, for this request.
    public var confirmed: Set<DoseConfirmation.Kind>
    /// The user chose carbs only when the remote asked whether to correct from `glucoseMgdl`.
    public var declineCorrection: Bool
    /// An extended bolus, with the split the user confirmed on the remote; `nil`: all of it now.
    public var extended: Extended?
    /// The remote's app handles a pump with no screen of its own; without it its request is refused on one
    /// (`availability`). Read only for a paired device (the watch, the Mac).
    public var handlesNoScreenPump: Bool

    /// An extended bolus a remote asks for: the user's choice and the split the remote showed for it, which
    /// the phone's own split must equal.
    public struct Extended: Sendable, Equatable {
        public var choice: ExtendedBolus.Choice
        public var nowUnits: Double
        public var laterUnits: Double
        public init(choice: ExtendedBolus.Choice, nowUnits: Double, laterUnits: Double) {
            self.choice = choice
            self.nowUnits = nowUnits
            self.laterUnits = laterUnits
        }
    }

    public init(
        id: String, peerId: String, surface: AccessPolicy.Surface, sentAt: Date?, amount: Amount?,
        glucoseMgdl: Int? = nil, includeStaleGlucose: Bool = false, confirmed: Set<DoseConfirmation.Kind> = [],
        declineCorrection: Bool = false, extended: Extended? = nil, handlesNoScreenPump: Bool = false
    ) {
        self.handlesNoScreenPump = handlesNoScreenPump
        self.id = id
        self.peerId = peerId
        self.surface = surface
        self.sentAt = sentAt
        self.amount = amount
        self.glucoseMgdl = glucoseMgdl
        self.includeStaleGlucose = includeStaleGlucose
        self.confirmed = confirmed
        self.declineCorrection = declineCorrection
        self.extended = extended
    }

    public var ledgerKey: RemoteBolusLedger.Key { .init(peerId: peerId, requestId: id) }

    /// Whether `recorded` is this same request, by what the remote sent rather than what the phone
    /// computed from it.
    public func isSameRequest(as recorded: DoseRequest) -> Bool {
        guard recorded.ledgerKey == ledgerKey, recorded.bgMgdl == glucoseMgdl else { return false }
        // An extended bolus is the same request only as the same split; one all now only as one all now.
        switch (recorded.shape, extended) {
        case (.now, nil): break
        case (.extended(let now, let later, let duration), let asked?):
            guard now == asked.nowUnits, later == asked.laterUnits, duration == asked.choice.duration else {
                return false
            }
        default: return false
        }
        switch amount {
        // Units the user dialed are the dose: all now, or the total of the split checked above, compared in
        // milliunits as the remote sent them, so the split's sum can't miss by a rounding.
        case .units(let units):
            return recorded.carbsGrams == nil
                && (recorded.totalUnits * 1000).rounded() == (units * 1000).rounded()
        case .calculator(.carbs(let grams), _): return recorded.carbsGrams == grams
        case .calculator(.insulin(let units), _):
            return recorded.carbsGrams == nil && recorded.foodInsulinUnits == units
        case nil: return false
        }
    }
}

/// The composer's answer to a remote request.
public enum RemoteDoseDecision: Sendable, Equatable {
    case deliver(ComposedDose)
    case refused(DoseRefusal)
    /// The ledger already holds this request. Answer with its outcome; it is never delivered again.
    case alreadyRecorded(BolusOutcome)
}

extension DoseComposer {
    /// Compose a remote's request. The remote has already had the user confirm on it; there's no
    /// prompt here, so every check either passes or refuses. A confirmation the request doesn't carry is
    /// refused with what to confirm, and the remote asks the user and sends a new request.
    ///
    /// - Parameter ledger: the ledger as it stands (`DurableBolusLedger.ledger`). A resent request is
    ///   answered from its entry before any other check, so a remote that missed an outcome gets it back
    ///   rather than a refusal computed from inputs that moved because of that very bolus. The same dose
    ///   delivered moments ago under another request ID is refused.
    public static func composeRemote(
        _ request: RemoteDoseRequest, ledger: RemoteBolusLedger, context: DoseContext
    ) -> RemoteDoseDecision {
        // A remote never speaks for the phone: phone rules would skip the remote switches, and the phone's
        // peer ID would share the phone's ledger entries.
        guard request.surface.isRemote, request.peerId != DoseRequest.Origin.phonePeerId else {
            return .refused(.notARemote)
        }
        if let recorded = ledger.entry(request.ledgerKey) {
            guard request.isSameRequest(as: recorded.request) else { return .refused(.requestIdReused) }
            return .alreadyRecorded(recorded.outcome)
        }
        // Refused before it became an entry: the same refusal again, never a second attempt at the dose.
        if let refusal = ledger.remoteRefusal(request.ledgerKey) { return .refused(.refusedBefore(refusal.reason)) }
        guard let amount = request.amount else { return .refused(.noDoseSpecified) }
        guard let sentAt = request.sentAt, !RemoteRequestFreshness.isStale(sentAt: sentAt, now: context.now) else {
            return .refused(.requestTooOld)
        }
        // Against the remote's stamp, which is its own clock. A bolus from another surface (the phone, another
        // remote) counts up to the skew its stamp may run ahead, so a watch clock fast by up to that much can't
        // pass a request composed before that bolus. Its own last bolus it knew of, so it is compared exactly,
        // and a second dose right after it isn't held back.
        if let last = context.lastDeliveryAt {
            let skew =
                context.lastDeliveryPeerId == request.peerId ? 0 : RemoteRequestFreshness.futureSkewToleranceSec
            if last > sentAt.addingTimeInterval(-skew) { return .refused(.supersededByDelivery) }
        }
        if let refusal = availability(
            surface: request.surface, context: context, watchHandlesNoScreenPump: request.handlesNoScreenPump)
        {
            return .refused(refusal)
        }

        let units: Double
        var carbsGrams: Double?
        var foodInsulin: Double?
        var iob: Double?
        var carbPart: Double?
        // What an extended bolus may spread: units dialed with no calculator are all food, as on the phone.
        var extendable: Double?
        var correction: Int?
        var usedStale = false
        var calculation: BolusCalculation?
        switch amount {
        case .units(let sent):
            guard sent.isFinite, sent >= 0 else { return .refused(.invalidAmount) }
            units = sent
        case .calculator(let food, let estimate):
            guard food.amount.isFinite, food.amount >= 0 else { return .refused(.invalidAmount) }
            guard let estimate, estimate.isFinite else { return .refused(.missingEstimate) }
            let inputs = CalculatorInputs(context: context)
            guard inputs.isVerified else { return .refused(.pumpSettingsNotVerified) }
            // Carbs turned on or off on the pump since the remote read its settings: its entry means
            // something else now (grams or units), so it's entered again, never converted.
            if inputs.takes(food) == false {
                return .refused(.carbEntryChanged(carbsOff: inputs.settings?.value.carbsOff == true))
            }
            if let refusal = oddCarbsRefusal(food, context: context) { return .refused(refusal) }
            (correction, usedStale) = remoteCorrectionGlucose(request, context: context)
            if let mgdl = correction, !CalculatorGlucose.isValid(mgdl: mgdl) {
                return .refused(.invalidGlucose(mgdl: mgdl))
            }
            guard let dose = inputs.units(food, glucoseMgdl: correction) else {
                return .refused(.pumpSettingsUnusable)
            }
            if differs(dose, estimate) { return .refused(.doseChanged(estimateUnits: estimate, doseUnits: dose)) }
            // A correction declined at another reading (or under 70) answered another question: when correcting
            // from this one changes the dose at all, the remote asks again with the new doses, so a correction
            // the user said no to is never sent, even within the limit.
            if request.declineCorrection, correction != nil,
                let carbsOnly = inputs.units(food, glucoseMgdl: nil), abs(dose - carbsOnly) > mismatchSlack
            {
                return .refused(.doseChanged(estimateUnits: estimate, doseUnits: dose))
            }
            units = dose
            // With carbs off no carb amount goes with the bolus.
            carbsGrams = food.isInsulin ? nil : food.carbsGrams
            foodInsulin = food.isInsulin ? food.amount : nil
            iob = inputs.calculatorInsulinOnBoardUnits
            carbPart = inputs.carbPart(of: dose, food: food, glucoseMgdl: correction)
            extendable = inputs.extendableFood(of: dose, food: food, glucoseMgdl: correction)
            calculation = inputs.record(
                // A remote corrects from the CGM only.
                food, glucoseMgdl: correction, typed: false, overridden: false,
                correctionDeclined: request.declineCorrection && correction == nil)
        }

        if let refusal = bounds(units, context: context) { return .refused(refusal) }
        // A limit that is set but isn't a usable number refuses everything rather than switching off.
        if let limit = context.remoteSizeLimitUnits, !(units <= limit) {
            return .refused(.aboveRemoteLimit(limit.isFinite ? limit : 0))
        }

        // An extended bolus by the same rules and checks as the phone's, split from these fresh reads. The
        // user confirmed a split on the remote: any other is refused with the new one, never delivered.
        var shape = DoseRequest.Shape.now(units: units)
        if let asked = request.extended {
            switch extendedShape(
                asked.choice, units: units, foodUnits: extendable ?? units, context: context, surface: request.surface)
            {
            case .failure(let refusal): return .refused(.extendedBolus(refusal))
            case .success(let extended):
                guard case .extended(let now, let later, let duration) = extended else {
                    return .refused(.noDoseSpecified)
                }
                guard abs(now - asked.nowUnits) < mismatchSlack, abs(later - asked.laterUnits) < mismatchSlack else {
                    return .refused(
                        .extendedBolus(.splitChanged(.init(nowUnits: now, laterUnits: later, duration: duration))))
                }
                shape = extended
            }
        }

        let dose = DoseRequest(
            id: request.id, origin: .remote(peerId: request.peerId, sentAt: sentAt), shape: shape,
            carbsGrams: carbsGrams, bgMgdl: request.glucoseMgdl, foodInsulinUnits: foodInsulin)
        // A remote that missed the outcome and resends under a new ID would otherwise dose twice.
        if ledger.hasRecentlyDeliveredDuplicate(peerId: request.peerId, doseKey: dose.doseKey, now: context.now) {
            return .refused(.recentlyDelivered)
        }
        // After the duplicate check, so a resend of a dose just delivered isn't offered to go on again.
        let needed = confirmations(units: units, context: context)
        if needed.contains(where: { !request.confirmed.contains($0.kind) }) {
            return .refused(.needsConfirmation(needed, units: units))
        }
        return .deliver(
            ComposedDose(
                request: dose, calculatorIOBUnits: iob, correctionGlucoseMgdl: correction,
                calculatorCarbUnits: carbPart, usedIncludedStaleGlucose: usedStale,
                notices: pumpNotices(units: units, context: context), calculation: calculation))
    }

    /// What a remote's status offers of an extended bolus on this pump: the longest duration its Control-IQ
    /// state allows, and its bolus step. `nil` when `surface` may not ask for one, or while an extended bolus is
    /// being delivered, which the composer refuses a second of (`extendedShape`). The composer checks every request
    /// again from fresh reads, so this only decides what the remote shows.
    public static func remoteExtendedOffer(
        surface: AccessPolicy.Surface, pump: PumpState, access: AccessPolicy.AccessContext,
        extendedBolusRunning: Bool = false
    ) -> (longest: TimeInterval, step: Double)? {
        let caps = pump.capabilities
        guard surface.isRemote, caps.offersRemoteBolus, !extendedBolusRunning,
            AccessPolicy.evaluate(.deliverExtendedBolus, surface: surface, context: access).allowed,
            GatedPumpWrite.deliverExtendedBolus.hasRequiredCapability(in: caps)
        else { return nil }
        return (ExtendedBolus.longestDuration(controlIQEnabled: pump.controlIQ?.value.isEnabled), caps.bolusStepUnits)
    }

    /// The glucose a remote carb dose corrects from. A fresh reading the pump doesn't caution against
    /// wins, unless the user declined to correct from that same reading and it is 70 mg/dL or more. A
    /// stale one is used only when the user asked to include it, it may be included at all, and it is the
    /// value the remote estimated from. Otherwise there is no correction: carbs only.
    private static func remoteCorrectionGlucose(_ request: RemoteDoseRequest, context: DoseContext) -> (
        mgdl: Int?, usedStale: Bool
    ) {
        if let fresh = glucoseForCorrection(context) {
            // Declined, as the phone's own question allows, from 70 mg/dL up; under it the reduction applies.
            // The answer holds for the reading it was given at, as the phone's does.
            if request.declineCorrection, request.glucoseMgdl == fresh.mgdl,
                fresh.mgdl >= CalculatorMessage.lowGlucoseMgdl
            {
                return (nil, false)
            }
            return (fresh.mgdl, false)
        }
        if request.declineCorrection { return (nil, false) }
        guard request.includeStaleGlucose, let reading = includableStaleReading(context),
            request.glucoseMgdl == reading.value.mgdl
        else { return (nil, false) }
        return (reading.value.mgdl, true)
    }
}
