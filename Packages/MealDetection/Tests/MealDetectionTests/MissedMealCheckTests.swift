import Foundation
import GlucoseEffects
import Testing
import faBolusCore

@testable import MealDetection

/// faBolus's inputs to Loop's detector: what each one maps to, and the checks that skip detection when an
/// input is missing or untrustworthy.
@Suite struct MissedMealCheckTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// One segment all day: basal 0.8 U/h, carb ratio 15 g/U, ISF 50 mg/dL/U (Loop's test settings).
    func profile(carbRatio: Double? = 15, isf: Int? = 50, basal: Double? = 0.8) -> InsulinDeliveryProfile {
        InsulinDeliveryProfile(
            profileID: 1, name: "Test", insulinDurationMinutes: 300, carbEntryEnabled: true,
            segments: [
                .init(
                    startMinute: 0, basalUnitsPerHour: basal, carbRatio: carbRatio, targetMgdl: 110,
                    insulinSensitivity: isf)
            ],
            wallClockOffset: 0)
    }

    /// Flat at 100 mg/dL, then `perMinute` mg/dL a minute for `riseMinutes` starting `riseStartMinutesAgo`,
    /// then flat.
    func glucose(
        riseStartMinutesAgo: Int = 65, riseMinutes: Int = 50, perMinute: Double = 3, source: String = "pump"
    ) -> [SourcedGlucoseReading] {
        stride(from: 180, through: 0, by: -5).map { minutesAgo in
            let intoRise = min(max(riseStartMinutesAgo - minutesAgo, 0), riseMinutes)
            return SourcedGlucoseReading(
                date: now.addingTimeInterval(-Double(minutesAgo) * 60), mgdl: 100 + Int(perMinute * Double(intoRise)),
                sourceID: source)
        }
    }

    func inputs(
        glucose: [SourcedGlucoseReading]? = nil, boluses: [PumpBolus] = [], carbs: [(date: Date, grams: Double)] = [],
        profile: InsulinDeliveryProfile? = nil, syncedMinutesAgo: Double = 1, bolusInProgress: Bool = false
    ) -> MissedMealInputs {
        MissedMealInputs(
            now: now, glucose: glucose ?? self.glucose(), boluses: boluses,
            deliveryChanges: [
                DeliveryChange(date: now.addingTimeInterval(-12 * 3600), kind: .basalRate, unitsPerHour: 0.8)
            ],
            carbs: carbs, profile: profile ?? self.profile(),
            historySyncedAt: now.addingTimeInterval(-syncedMinutesAgo * 60),
            bolusInProgress: bolusInProgress, freshness: FreshnessThresholds())
    }

    func bolus(minutesAgo: Double, units: Double, automatic: Bool = false, carbs: Double? = 0, extended: Bool = false)
        -> PumpBolus
    {
        PumpBolus(
            date: now.addingTimeInterval(-minutesAgo * 60), units: units, bolusId: Int(minutesAgo),
            detail: BolusDetail(bolusId: Int(minutesAgo), automatic: automatic, carbGrams: carbs, extended: extended))
    }

    func status(_ result: MissedMealCheckResult) -> MissedMealStatus? {
        if case .evaluated(let detection) = result { return detection.status }
        return nil
    }

    func skip(_ result: MissedMealCheckResult) -> MissedMealSkip? {
        if case .skipped(let reason) = result { return reason }
        return nil
    }

    // MARK: Detection on faBolus's inputs

    @Test func anUnexplainedRiseIsAMissedMeal() throws {
        let result = MissedMealCheck.evaluate(inputs())
        guard case .hasMissedMeal(let start, let carbs) = try #require(status(result)) else {
            Issue.record("expected a missed meal, got \(result)")
            return
        }
        #expect(start <= now.addingTimeInterval(-MissedMealSettings.minRecency))
        #expect(carbs >= MissedMealSettings.minCarbThreshold)
    }

    /// Loop's rate threshold: the unexplained rise must average 2 mg/dL a minute since the meal began, so a
    /// rise that ended long ago (an old meal) isn't announced.
    @Test func aRiseThatEndedLongAgoIsNotAnnounced() {
        let old = glucose(riseStartMinutesAgo: 95, riseMinutes: 50, perMinute: 3)
        #expect(status(MissedMealCheck.evaluate(inputs(glucose: old))) == .noMissedMeal)
    }

    @Test func flatGlucoseIsNoMissedMeal() {
        #expect(status(MissedMealCheck.evaluate(inputs(glucose: glucose(riseMinutes: 0)))) == .noMissedMeal)
    }

    /// Tia's case with carb entry on: a meal logged with carbs and its bolus explains its own rise, and the
    /// alert still fires for an unbolused dessert after it.
    @Test func aLoggedMealDoesNotHideAnUnloggedOneAfterIt() throws {
        let meal = (date: now.addingTimeInterval(-110 * 60), grams: 30.0)
        let mealBolus = bolus(minutesAgo: 110, units: 2, carbs: 30)
        let result = MissedMealCheck.evaluate(inputs(boluses: [mealBolus], carbs: [meal]))
        guard case .hasMissedMeal = try #require(status(result)) else {
            Issue.record("expected the dessert to be found, got \(result)")
            return
        }
    }

    /// An under-bolused meal: the carbs were logged right but the bolus was half what they needed. The logged
    /// carbs explain the rise, so this isn't a missed meal; the high is Control-IQ's and the pump's high
    /// alert's to handle, not this alert's.
    @Test func anUnderBolusedMealWithItsCarbsLoggedIsNotAMissedMeal() throws {
        let meal = (date: now.addingTimeInterval(-60 * 60), grams: 45.0)
        // 45 g at 15 g/U needs 3 U; 1.5 U went in, and glucose is still climbing.
        let halfBolus = bolus(minutesAgo: 60, units: 1.5, carbs: 45)
        let rise = glucose(riseStartMinutesAgo: 55, riseMinutes: 55, perMinute: 2.5)
        let result = MissedMealCheck.evaluate(inputs(glucose: rise, boluses: [halfBolus], carbs: [meal]))
        #expect(status(result) == .noMissedMeal, "\(result)")
        // The same rise with the carbs missing from the log is a missed meal: the logged carbs are what
        // explain it.
        let unlogged = MissedMealCheck.evaluate(inputs(glucose: rise, boluses: [halfBolus]))
        guard case .hasMissedMeal = try #require(status(unlogged)) else {
            Issue.record("expected a missed meal without the carbs logged, got \(unlogged)")
            return
        }
    }

    /// The other way to under-bolus: fewer carbs logged than eaten, bolused for what was logged. The carbs not
    /// logged are found, as Loop finds them.
    @Test func carbsLoggedShortOfTheMealAreFound() throws {
        let logged = (date: now.addingTimeInterval(-60 * 60), grams: 15.0)
        let bolusForLogged = bolus(minutesAgo: 60, units: 1, carbs: 15)
        let rise = glucose(riseStartMinutesAgo: 55, riseMinutes: 55, perMinute: 3)
        let result = MissedMealCheck.evaluate(inputs(glucose: rise, boluses: [bolusForLogged], carbs: [logged]))
        guard case .hasMissedMeal(_, let carbs) = try #require(status(result)) else {
            Issue.record("expected the unlogged carbs to be found, got \(result)")
            return
        }
        #expect(carbs >= MissedMealSettings.minCarbThreshold)
    }

    @Test func aBolusWithCarbsDoesNotSuppressDetection() {
        let result = MissedMealCheck.evaluate(inputs(boluses: [bolus(minutesAgo: 90, units: 1, carbs: 15)]))
        #expect(skip(result) == nil)
    }

    @Test func controlIQsOwnBolusDoesNotSuppressDetection() {
        let result = MissedMealCheck.evaluate(
            inputs(boluses: [bolus(minutesAgo: 30, units: 0.5, automatic: true, carbs: nil)]))
        #expect(skip(result) == nil)
    }

    // MARK: Suppression and skips

    @Test func aRecentBolusWithoutCarbsSuppressesIt() {
        let result = MissedMealCheck.evaluate(inputs(boluses: [bolus(minutesAgo: 40, units: 3)]))
        #expect(skip(result) == .bolusWithoutCarbs(now.addingTimeInterval(-40 * 60)))
    }

    /// A bolus whose detail records never arrived is taken as one without carbs: it suppresses.
    @Test func aBolusWithNoDetailSuppressesIt() {
        let bare = PumpBolus(date: now.addingTimeInterval(-20 * 60), units: 2, bolusId: nil, detail: nil)
        #expect(skip(MissedMealCheck.evaluate(inputs(boluses: [bare]))) == .bolusWithoutCarbs(bare.date))
    }

    @Test func aBolusBeforeTheLookbackDoesNotSuppressIt() {
        let result = MissedMealCheck.evaluate(inputs(boluses: [bolus(minutesAgo: 150, units: 0.2)]))
        #expect(skip(result) == nil)
    }

    /// Carb entry off: with no carb ratio from the pump, Loop's meal threshold can't be computed, so the
    /// detector doesn't run (owner, 2026-12-10). No ratio is ever assumed.
    @Test func noCarbRatioMeansNoDetection() {
        #expect(skip(MissedMealCheck.evaluate(inputs(profile: profile(carbRatio: nil)))) == .noCarbRatio)
    }

    @Test func noLoggedCarbsIsNotAnError() {
        #expect(skip(MissedMealCheck.evaluate(inputs(carbs: []))) == nil)
    }

    @Test func noProfileMeansNoDetection() {
        var noProfile = inputs()
        noProfile.profile = nil
        #expect(skip(MissedMealCheck.evaluate(noProfile)) == .noProfile)
    }

    @Test func aMissingSensitivityOrBasalMeansNoDetection() {
        #expect(skip(MissedMealCheck.evaluate(inputs(profile: profile(isf: nil)))) == .noInsulinSensitivity)
        #expect(skip(MissedMealCheck.evaluate(inputs(profile: profile(basal: nil)))) == .noScheduledBasal)
    }

    /// Staleness comes from the measurement time: readings that stopped 10 minutes ago are stale however
    /// recently the phone received them.
    @Test func staleGlucoseByMeasurementTimeMeansNoDetection() {
        let stopped = glucose().filter { $0.date <= now.addingTimeInterval(-10 * 60) }
        #expect(skip(MissedMealCheck.evaluate(inputs(glucose: stopped))) == .staleGlucose)
        #expect(skip(MissedMealCheck.evaluate(inputs(glucose: []))) == .staleGlucose)
    }

    @Test func historyThatHasntSyncedMeansNoDetection() {
        #expect(skip(MissedMealCheck.evaluate(inputs(syncedMinutesAgo: 20))) == .historyNotCurrent)
    }

    @Test func aBolusInProgressMeansNoDetection() {
        #expect(skip(MissedMealCheck.evaluate(inputs(bolusInProgress: true))) == .bolusInProgress)
    }

    @Test func anExtendedBolusStillActingMeansNoDetection() {
        let result = MissedMealCheck.evaluate(
            inputs(boluses: [bolus(minutesAgo: 200, units: 2, carbs: 30, extended: true)]))
        #expect(skip(result) == .extendedBolus)
    }

    @Test func unknownBasalBeforeTheLookbackMeansNoDetection() {
        var late = inputs()
        late.deliveryChanges = [
            DeliveryChange(date: now.addingTimeInterval(-60 * 60), kind: .basalRate, unitsPerHour: 0.8)
        ]
        #expect(skip(MissedMealCheck.evaluate(late)) == .basalHistoryIncomplete)
    }

    /// Readings from two sources are never compared with each other: a jump between sensors isn't a rise.
    @Test func aJumpBetweenSourcesIsNotARise() {
        let pump = glucose(riseMinutes: 0, source: "pump").filter { $0.date < now.addingTimeInterval(-60 * 60) }
        let backup = glucose(riseMinutes: 0, source: "dexcom").filter { $0.date >= now.addingTimeInterval(-60 * 60) }
            .map { SourcedGlucoseReading(date: $0.date, mgdl: $0.mgdl + 120, sourceID: $0.sourceID) }
        #expect(status(MissedMealCheck.evaluate(inputs(glucose: pump + backup))) == .noMissedMeal)
    }
}
