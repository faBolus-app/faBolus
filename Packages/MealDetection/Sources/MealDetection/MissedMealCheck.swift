import Foundation
import GlucoseEffects
import faBolusCore

/// What faBolus holds for Loop's missed-meal detector, gathered by the app. Everything comes from the
/// pump or a glucose source as read; nothing here is a setting faBolus makes up.
public struct MissedMealInputs: Sendable {
    public var now: Date
    /// Stored readings, dated by measurement time, oldest first.
    public var glucose: [SourcedGlucoseReading]
    /// Completed boluses from the pump's history, with their details.
    public var boluses: [PumpBolus]
    /// The pump's delivered basal rate changes, suspends and resumes, with the one in effect before the window.
    public var deliveryChanges: [DeliveryChange]
    /// Carbs the pump logged (its calculator's carb entries).
    public var carbs: [(date: Date, grams: Double)]
    /// The pump's active profile, read whole.
    public var profile: InsulinDeliveryProfile?
    /// When pump history last synced. A bolus given while the phone couldn't reach the pump would be missing
    /// from the insulin, and its meal would look missed.
    public var historySyncedAt: Date?
    /// A bolus is being delivered now (from any source).
    public var bolusInProgress: Bool
    public var freshness: FreshnessThresholds

    public init(
        now: Date, glucose: [SourcedGlucoseReading], boluses: [PumpBolus], deliveryChanges: [DeliveryChange],
        carbs: [(date: Date, grams: Double)], profile: InsulinDeliveryProfile?, historySyncedAt: Date?,
        bolusInProgress: Bool, freshness: FreshnessThresholds
    ) {
        self.now = now
        self.glucose = glucose
        self.boluses = boluses
        self.deliveryChanges = deliveryChanges
        self.carbs = carbs
        self.profile = profile
        self.historySyncedAt = historySyncedAt
        self.bolusInProgress = bolusInProgress
        self.freshness = freshness
    }
}

/// Why the detector didn't run. Each is a missing or untrustworthy input, so the check fails closed: no
/// detection rather than one from a guess.
public enum MissedMealSkip: Equatable, Sendable {
    /// The pump's profile hasn't been read.
    case noProfile
    /// A segment in the lookback has no carb ratio (Loop's meal threshold needs one).
    case noCarbRatio
    /// A segment in the lookback has no correction factor.
    case noInsulinSensitivity
    /// A segment has no basal rate: the insulin can't be compared with the scheduled basal.
    case noScheduledBasal
    /// No reading, or the newest is older than the stale limit by its measurement time.
    case staleGlucose
    /// Pump history hasn't synced recently.
    case historyNotCurrent
    /// The delivered basal before the lookback isn't known.
    case basalHistoryIncomplete
    /// A bolus is being delivered: its insulin isn't in the history yet.
    case bolusInProgress
    /// A bolus without carbs in the lookback, at this time. faBolus can't tell what food it covered (a
    /// correction, or food entered as insulin units with carb entry off), so it is taken as addressed.
    case bolusWithoutCarbs(Date)
    /// An extended bolus whose insulin is still acting: the history doesn't time its delivery.
    case extendedBolus
}

public enum MissedMealCheckResult: Sendable {
    case skipped(MissedMealSkip)
    case evaluated(MissedMealDetection)
}

/// Loop's missed-meal detection on faBolus's inputs. It builds what LoopAlgorithm builds for Loop (insulin
/// effects from the doses relative to the scheduled basal, the counteraction they leave in glucose, and the
/// logged carbs' effects) and passes them to Loop's detector. faBolus's differences from Loop:
///
/// - The schedules are the pump's profile, read whole, placed on the pump's clock.
/// - The insulin model is Loop's default, rapid-acting adult: the pump's insulin duration isn't a model Loop's
///   math can use, and the pump's own IOB curve isn't Loop's.
/// - Carb entries are the pump's (carbs entered in its calculator), with Loop's default absorption time:
///   the pump keeps none.
/// - A bolus without carbs suppresses detection (Loop has no such rule: in Loop a bolus without carbs is
///   exactly a missed meal, but on a pump with carb entry off every meal bolus has none).
/// - A bolus in progress skips detection, where Loop delays the notification up to 4 minutes for its own
///   autobolus: here the bolus may be the user's own, for this meal.
/// - Stale glucose, unsynced history, an incomplete profile or basal history, or an extended bolus skip it.
public enum MissedMealCheck {
    /// Loop's insulin effect duration (rapid-acting adult: 6 h) plus the 10 minutes of its delay.
    static let insulinLookback = ExponentialInsulinModelPreset.rapidActingAdult.effectDuration
    /// Carbs entered this long before now can still be absorbing (Loop's slow absorption time).
    static let carbLookback: TimeInterval = 5 * 60 * 60
    /// How old the last history sync may be.
    public static let historyMaxAge: TimeInterval = 15 * 60
    /// The insulin model faBolus uses for the effects.
    static let insulinModel = ExponentialInsulinModelPreset.rapidActingAdult

    public static func evaluate(_ inputs: MissedMealInputs) -> MissedMealCheckResult {
        let now = inputs.now
        guard let profile = inputs.profile else { return .skipped(.noProfile) }
        // Glucose: current by its measurement time, never by when it was received.
        guard let newest = inputs.glucose.filter({ $0.date <= now.addingTimeInterval(5 * 60) }).last,
            !GlucoseFreshness.isStale(newest.date, thresholds: inputs.freshness, now: now)
        else { return .skipped(.staleGlucose) }
        guard let synced = inputs.historySyncedAt, now.timeIntervalSince(synced) <= historyMaxAge else {
            return .skipped(.historyNotCurrent)
        }
        guard !inputs.bolusInProgress else { return .skipped(.bolusInProgress) }

        let detectionStart = now.addingTimeInterval(-MissedMealSettings.maxRecency)
        for bolus in inputs.boluses where bolus.date >= detectionStart && bolus.date <= now {
            let automatic = bolus.detail?.automatic == true
            let carbs = bolus.detail?.carbGrams ?? 0
            if !automatic && carbs <= 0 { return .skipped(.bolusWithoutCarbs(bolus.date)) }
        }
        let doseStart = detectionStart.addingTimeInterval(-insulinLookback)
        if inputs.boluses.contains(where: { $0.detail?.extended == true && $0.date >= doseStart }) {
            return .skipped(.extendedBolus)
        }

        // The profile over the whole span the effects need, as Loop's schedules.
        let segments = profile.timeline(
            from: doseStart.addingTimeInterval(-60 * 60), to: now.addingTimeInterval(60 * 60))
        guard !segments.isEmpty else { return .skipped(.noProfile) }
        var sensitivity: [AbsoluteScheduleValue<Double>] = []
        var carbRatio: [AbsoluteScheduleValue<Double>] = []
        var scheduledBasal: [AbsoluteScheduleValue<Double>] = []
        for (index, entry) in segments.enumerated() {
            let end = index + 1 < segments.count ? segments[index + 1].start : now.addingTimeInterval(60 * 60)
            guard let isf = entry.segment.insulinSensitivity else { return .skipped(.noInsulinSensitivity) }
            guard let ratio = entry.segment.carbRatio else { return .skipped(.noCarbRatio) }
            guard let basal = entry.segment.basalUnitsPerHour else { return .skipped(.noScheduledBasal) }
            sensitivity.append(AbsoluteScheduleValue(startDate: entry.start, endDate: end, value: Double(isf)))
            carbRatio.append(AbsoluteScheduleValue(startDate: entry.start, endDate: end, value: ratio))
            scheduledBasal.append(AbsoluteScheduleValue(startDate: entry.start, endDate: end, value: basal))
        }

        // Delivered basal as doses; the rate in effect at the start must be known.
        let basal = DeliveredBasal(changes: inputs.deliveryChanges, from: doseStart, to: now)
        guard let firstStep = basal.steps.first, firstStep.start <= doseStart else {
            return .skipped(.basalHistoryIncomplete)
        }
        var doses: [InsulinDelivery] = basal.steps.compactMap { step in
            guard step.end > step.start else { return nil }
            return .basal(from: step.start, to: step.end, unitsPerHour: step.unitsPerHour, model: insulinModel)
        }
        // A bolus is timed at its completion record.
        for bolus in inputs.boluses where bolus.date >= doseStart && bolus.date <= now {
            doses.append(.bolus(at: bolus.date, units: bolus.units, model: insulinModel))
        }
        doses.sort { $0.startDate < $1.startDate }

        let samples = inputs.glucose
            .filter { $0.date >= detectionStart.addingTimeInterval(-10 * 60) && $0.date <= now }
            .map { GlucoseSample(provenanceIdentifier: $0.sourceID, startDate: $0.date, mgdl: Double($0.mgdl)) }

        // What LoopAlgorithm does: doses relative to the scheduled basal, their effects over the doses' span
        // and the glucose's, and the counteraction the glucose shows against them.
        let relative = doses.annotated(with: scheduledBasal)
        var interval = relative.effectsInterval() ?? DateInterval(start: now, end: now)
        if let first = samples.first?.startDate, first < interval.start {
            interval = DateInterval(start: first, end: interval.end)
        }
        if let last = samples.last?.startDate, last > interval.end {
            interval = DateInterval(start: interval.start, end: last)
        }
        let insulinEffects = relative.glucoseEffects(
            insulinSensitivityHistoryMgdlPerUnit: sensitivity, from: interval.start, to: interval.end)
        let counteraction = samples.counteractionEffects(to: insulinEffects)

        // The logged carbs' effects, as Loop's detector tests build them: from 3 hours back.
        let carbEntries = inputs.carbs
            .filter { $0.date >= now.addingTimeInterval(-carbLookback) && $0.date <= now && $0.grams > 0 }
            .map { CarbEntryValue(startDate: $0.date, grams: $0.grams) }
        let carbEffects =
            carbEntries.isEmpty
            ? []
            : carbEntries.map(to: counteraction, carbRatio: carbRatio, insulinSensitivityMgdlPerUnit: sensitivity)
                .dynamicGlucoseEffects(
                    from: now.addingTimeInterval(-3 * 60 * 60), carbRatios: carbRatio,
                    insulinSensitivitiesMgdlPerUnit: sensitivity,
                    absorptionModel: CarbAbsorptionModel.piecewiseLinear.model)

        return .evaluated(
            MissedMealDetector.hasMissedMeal(
                at: now, glucoseSamples: samples, insulinCounteractionEffects: counteraction, carbEffects: carbEffects,
                sensitivity: sensitivity, carbRatio: carbRatio))
    }
}
