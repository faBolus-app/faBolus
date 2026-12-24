import Testing
import Foundation
@testable import faBolusCore

/// Decay-to-unknown for pump-derived DISPLAY values: a value the pump reported once but whose read has since gone quiet
/// stops being presented as current and renders unknown.
///
/// Two invariants every test here exists to hold apart:
///  1. **The gate is AGE, never VALUE.** A dead battery (`0%`) is a real
///     reading and must keep rendering as `0` while FRESH. Every decay assertion below is paired with a
///     matched still-fresh assertion and a matched genuine-zero assertion.
///  2. **The observation itself is kept.** `battery` stays set once read, so "was it ever
///     reported" keeps its meaning. The decay lives only in the `…IfFresh(now:)` accessors.
///
/// Dates are deliberately chosen far from any plausible window (10 s vs 24 h), so these tests hold for
/// any glucose window a user could choose; `PumpValueDecayWindowTests` below passes its own.
struct PumpValueDecayTests {

    private static let now = Date(timeIntervalSince1970: 1_000_000)
    /// 10 s old — fresh for every selectable `glucoseStaleMinutes` (the minimum option is 4 min).
    private static let freshInstant = now.addingTimeInterval(-10)
    /// 24 h old — decayed for every selectable `glucoseStaleMinutes` (the maximum option is 20 min).
    private static let quietInstant = now.addingTimeInterval(-24 * 3600)

    static func read<T>(_ value: T, at instant: Date) -> Observed<T> {
        Observed(value, measuredAt: instant, receivedAt: instant)
    }

    // MARK: - Battery

    @Test func batteryDecaysToUnknownOnceTheReadGoesQuiet() {
        var s = PumpState()
        s.battery = Self.read(PumpBattery(percent: 84, isCharging: false), at: Self.quietInstant)
        #expect(s.batteryIfFresh(thresholds: .standard, now: Self.now) == nil)
    }

    @Test func batteryStillShowsWhileTheReadIsFresh() {
        var s = PumpState()
        s.battery = Self.read(PumpBattery(percent: 84, isCharging: false), at: Self.freshInstant)
        #expect(s.batteryIfFresh(thresholds: .standard, now: Self.now)?.percent == 84)
    }

    @Test func aGenuinelyDeadBatteryStillReadsAsZeroWhileFresh() {
        var s = PumpState()
        s.battery = Self.read(PumpBattery(percent: 0, isCharging: nil), at: Self.freshInstant)
        #expect(
            s.batteryIfFresh(thresholds: .standard, now: Self.now)?.percent == 0,
            "0 % is a real reading — the gate is AGE, never value")
    }

    // MARK: - Never-read and untrustworthy-clock cases

    @Test func neverReadIsStillUnknown() {
        let s = PumpState()  // no receipts at all
        #expect(s.batteryIfFresh(thresholds: .standard, now: Self.now) == nil)
        #expect(s.battery == nil)
    }

    @Test func aFutureDatedReadingNeverPresentsAsFresh() {
        // Beyond `GlucoseFreshness.futureSkewTolerance` the reading came from a fast clock, so the
        // value's true age is unknowable. Same handling the glucose feed already gets — without it a
        // future-dated reading would never age out.
        let ahead = Self.now.addingTimeInterval(GlucoseFreshness.futureSkewTolerance + 60)
        var s = PumpState()
        s.battery = Self.read(PumpBattery(percent: 84, isCharging: nil), at: ahead)
        #expect(s.batteryIfFresh(thresholds: .standard, now: Self.now) == nil)
    }

    // The dose inputs (IOB, therapy) decay on their OWN pre-existing windows, not this one. Their
    // contract — including the display-equals-dose-gate guarantee — lives in `DoseInputDecayTests`, and
    // the reason the two groups use different windows is pinned in
    // `PumpValueDecayWindowTests.theCgmWindowCanBeConfiguredEitherSideOfTheIobDoseGate`.
}

/// The display values follow the glucose window passed in.
struct PumpValueDecayWindowTests {

    /// The decay window IS the glucose staleness window: changing it moves the pump-value boundary.
    @Test func decayUsesTheCgmStalenessWindowAndNothingElse() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let t = FreshnessThresholds(glucoseStaleAfter: 120)

        var s = PumpState()
        s.battery = PumpValueDecayTests.read(
            PumpBattery(percent: 84, isCharging: nil), at: now.addingTimeInterval(-110))
        #expect(s.batteryIfFresh(thresholds: t, now: now)?.percent == 84, "110 s < 120 s window → still current")

        s.battery = PumpValueDecayTests.read(
            PumpBattery(percent: 84, isCharging: nil), at: now.addingTimeInterval(-130))
        #expect(s.batteryIfFresh(thresholds: t, now: now) == nil, "130 s > 120 s window → decayed")
    }

    /// The boundary is `>`, not `>=`, matching `GlucoseFreshness.isStale`. A genuine zero exactly AT the
    /// window is still a reading.
    @Test func aGenuineZeroExactlyAtTheWindowIsStillAReading() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let t = FreshnessThresholds(glucoseStaleAfter: 120)

        var s = PumpState()
        s.battery = PumpValueDecayTests.read(PumpBattery(percent: 0, isCharging: nil), at: now.addingTimeInterval(-120))
        #expect(s.batteryIfFresh(thresholds: t, now: now)?.percent == 0)
    }

    /// **This test is a DECISION PIN. Do not delete it to "simplify to one staleness window".**
    ///
    /// By design, the battery decays on the glucose window, while the two DOSE INPUTS decay on their OWN windows
    /// (`insulinOnBoardStaleAfter` / `therapyStaleAfter`), the ones `DoseComposer` verifies them on, so display and
    /// dose gate cannot disagree for any user setting. Three windows app-wide are the price of that guarantee. Don't
    /// move `therapyStaleAfter` onto the CGM window (that would change the dose path).
    ///
    /// This test is the reason the decision cannot be quietly undone: the glucose window may be set on
    /// BOTH sides of the IOB dose gate (down to 4 min, below the
    /// 5-min window; up to 20 min, above the 15-min therapy window). So binding a dose input's display to
    /// the CGM window creates a span in which the row reads "unknown" while the calculator silently still
    /// uses the value — or the reverse. Anyone consolidating to one window must first answer this test.
    @Test func theCgmWindowCanBeConfiguredEitherSideOfTheIobDoseGate() {
        // 4.5 min: past a 4-min glucose window, inside the 5-min IOB one.
        let short = FreshnessThresholds(glucoseStaleAfter: 4 * 60)
        let iob = DoseInputGate(iobAge: 270, freshness: short)
        #expect(iob.pump.insulinOnBoardIfFresh(thresholds: short, now: iob.now) == 0.5)
        #expect(iob.phonePrompt == nil && iob.phoneDelivers && iob.remoteDelivers)

        // 17 min: inside a 20-min glucose window, past the 15-min therapy one.
        let long = FreshnessThresholds(glucoseStaleAfter: 20 * 60)
        let therapy = DoseInputGate(settingsAge: 17 * 60, freshness: long)
        #expect(therapy.pump.bolusCalculatorIfFresh(thresholds: long, now: therapy.now) == nil)
        #expect(therapy.phonePrompt == .therapy && therapy.remoteRefusesUnverified)
    }
}

/// What `DoseComposer` does with a 60 g carb dose, from the phone and from a remote, when the pump's IOB and
/// calculator settings were read these ages ago. The attempt began before both readings, so only their windows decide.
private struct DoseInputGate {
    typealias F = DoseFixtures
    let pump: PumpState
    let now = F.now
    private let phone: PhoneDoseDecision
    private let remote: RemoteDoseDecision

    init(iobAge: TimeInterval = 2, settingsAge: TimeInterval = 2, freshness: FreshnessThresholds = .standard) {
        var pump = F.pump(glucose: nil)
        pump.insulinOnBoard = F.observed(0.5, age: iobAge)
        pump.bolusCalculator = F.observed(F.settings, age: settingsAge)
        self.pump = pump
        var context = F.context(pump: pump, freshness: freshness)
        context.inputsRequestedAt = .distantPast
        phone = DoseComposer.composePhone(
            F.phone(.calculator(carbsGrams: 60, glucose: .none, recommendedUnits: 6, enteredUnits: 6)),
            context: context)
        remote = DoseComposer.composeRemote(
            F.remote(F.carbs(60, estimate: 6), glucose: nil), ledger: .init(), context: context)
    }

    var phoneDelivers: Bool { phone.dose?.units == 6 }
    var remoteDelivers: Bool { remote.dose?.units == 6 }
    var remoteRefusesUnverified: Bool { remote.refusal == .pumpSettingsNotVerified }
    /// The input the phone asks about before it uses a last-known value, if it asks.
    var phonePrompt: CalcInputGate.Kind? { phone.prompt?.kind }
}

/// Decay for the two DOSE INPUTS — active insulin and the therapy parameters. By design, each is bound to its OWN pre-existing
/// window (`insulinOnBoardStaleAfter` 300 s / `therapyStaleAfter` 900 s), NOT to the CGM window
/// the display-only fields use.
///
/// **Why, in one sentence:** display decay and the dose gate then fire on the same predicate by
/// construction, so they cannot disagree for any user setting of `glucoseStaleMinutes`.
///
/// These tests do not pin or mutate any global threshold: 10 s is fresh for both windows and 24 h is
/// decayed for both, so the suite stays parallel-safe.
struct DoseInputDecayTests {

    private static let now = Date(timeIntervalSince1970: 1_000_000)
    private static let freshInstant = now.addingTimeInterval(-10)
    private static let quietInstant = now.addingTimeInterval(-24 * 3600)
    private static let calculator = BolusCalculatorSettings(
        carbRatio: 12, correctionFactor: 45, targetMgdl: 110, maxBolusUnits: 10)

    // MARK: - Active insulin

    @Test func iobDecaysToUnknownOnceTheReadGoesQuiet() {
        var s = PumpState()
        s.insulinOnBoard = PumpValueDecayTests.read(1.4, at: Self.quietInstant)
        #expect(s.insulinOnBoardIfFresh(thresholds: .standard, now: Self.now) == nil)
    }

    @Test func iobStillShowsWhileTheReadIsFresh() {
        var s = PumpState()
        s.insulinOnBoard = PumpValueDecayTests.read(1.4, at: Self.freshInstant)
        #expect(s.insulinOnBoardIfFresh(thresholds: .standard, now: Self.now) == 1.4)
    }

    @Test func aGenuineZeroActiveInsulinStillReadsAsZeroWhileFresh() {
        var s = PumpState()
        s.insulinOnBoard = PumpValueDecayTests.read(0, at: Self.freshInstant)
        #expect(
            s.insulinOnBoardIfFresh(thresholds: .standard, now: Self.now) == 0,
            "0 U of active insulin is the common state between boluses — a real reading, not an absence")
    }

    /// Ages across a window's edge, a day, and a clock ahead of the phone's inside and past the skew tolerance.
    private static func ages(around window: TimeInterval) -> [TimeInterval] {
        let skew = CalcInputFreshness.futureSkewTolerance
        return [0, 1, window - 1, window, window + 1, window * 2, 24 * 3600, 1 - skew, -skew - 1]
    }

    /// The guarantee itself: while the IOB row shows a value the composer uses it, and once the row shows unknown
    /// the phone asks before using it and a remote's dose is refused. Swept across the IOB window's edge.
    @Test func iobDisplayDecayAndTheIobDoseGateFireTogetherAtEveryAge() {
        let freshness = FreshnessThresholds.standard
        var shownCount = 0
        let ages = Self.ages(around: freshness.insulinOnBoardStaleAfter)
        for age in ages {
            let gate = DoseInputGate(iobAge: age)
            let shown = gate.pump.insulinOnBoardIfFresh(thresholds: freshness, now: gate.now) != nil
            shownCount += shown ? 1 : 0
            #expect(gate.phoneDelivers == shown && gate.remoteDelivers == shown, "IOB at age \(age) s")
            #expect(gate.phonePrompt == (shown ? nil : .iob), "IOB at age \(age) s")
            #expect(gate.remoteRefusesUnverified == !shown, "IOB at age \(age) s")
        }
        #expect(shownCount == 5 && ages.count == 9, "both sides of the window were tried")
    }

    // MARK: - Therapy parameters

    @Test func therapyParametersDecayToUnknownOnceTheReadGoesQuiet() {
        var s = PumpState()
        s.bolusCalculator = PumpValueDecayTests.read(Self.calculator, at: Self.quietInstant)
        #expect(s.bolusCalculatorIfFresh(thresholds: .standard, now: Self.now) == nil)
    }

    @Test func therapyParametersStillShowWhileTheReadIsFresh() {
        var s = PumpState()
        s.bolusCalculator = PumpValueDecayTests.read(Self.calculator, at: Self.freshInstant)
        #expect(s.bolusCalculatorIfFresh(thresholds: .standard, now: Self.now) == Self.calculator)
    }

    /// The genuine-zero rule does NOT extend to these, and that asymmetry is deliberate. A carb ratio, a
    /// correction factor and a target of `0` are physically impossible, so such a set is not a reading.
    /// The battery is the opposite: `0` is a real reading there.
    @Test func zeroIsNotARealTherapyReadingAndStaysUnknownEvenWhenFresh() {
        for bad in [
            BolusCalculatorSettings(carbRatio: 0, correctionFactor: 45, targetMgdl: 110, maxBolusUnits: 10),
            BolusCalculatorSettings(carbRatio: 12, correctionFactor: 0, targetMgdl: 110, maxBolusUnits: 10),
            BolusCalculatorSettings(carbRatio: 12, correctionFactor: 45, targetMgdl: 0, maxBolusUnits: 10),
            BolusCalculatorSettings(carbRatio: .nan, correctionFactor: 45, targetMgdl: 110, maxBolusUnits: 10)
        ] {
            var s = PumpState()
            s.bolusCalculator = PumpValueDecayTests.read(bad, at: Self.freshInstant)
            #expect(s.bolusCalculatorIfFresh(thresholds: .standard, now: Self.now) == nil)
            #expect(
                s.isBolusCalculatorStale(thresholds: .standard, now: Self.now),
                "an unusable set must make the calculator prompt")
        }
    }

    /// The same guarantee for the calculator settings, across the therapy window's edge.
    @Test func therapyDisplayDecayAndTheTherapyDoseGateFireTogetherAtEveryAge() {
        let freshness = FreshnessThresholds.standard
        var shownCount = 0
        let ages = Self.ages(around: freshness.therapyStaleAfter)
        for age in ages {
            let gate = DoseInputGate(settingsAge: age)
            let shown = gate.pump.bolusCalculatorIfFresh(thresholds: freshness, now: gate.now) != nil
            shownCount += shown ? 1 : 0
            #expect(gate.phoneDelivers == shown && gate.remoteDelivers == shown, "settings at age \(age) s")
            #expect(gate.phonePrompt == (shown ? nil : .therapy), "settings at age \(age) s")
            #expect(gate.remoteRefusesUnverified == !shown, "settings at age \(age) s")
        }
        #expect(shownCount == 5 && ages.count == 9, "both sides of the window were tried")
    }

    // MARK: - The observations stay available to the calculator

    /// The calculator is handed the observed values plus the stale gates; an aged state must still hold
    /// the values, and the gates that make the calculator PROMPT on them must fire.
    @Test func theCalculatorInputsAreKeptWhileTheirGatesFire() {
        var aged = PumpState()
        aged.insulinOnBoard = PumpValueDecayTests.read(1.4, at: Self.quietInstant)
        aged.bolusCalculator = PumpValueDecayTests.read(Self.calculator, at: Self.quietInstant)

        #expect(aged.insulinOnBoardIfFresh(thresholds: .standard, now: Self.now) == nil)  // display decays…
        #expect(aged.insulinOnBoard?.value == 1.4)  // …the observation does not
        #expect(aged.bolusCalculator?.value == Self.calculator)
        #expect(aged.isInsulinOnBoardStale(thresholds: .standard, now: Self.now))
        #expect(aged.isBolusCalculatorStale(thresholds: .standard, now: Self.now))
    }

    /// A future-dated reading is untrustworthy, not fresh.
    @Test func aFutureDatedReadingNeverPresentsAnyDoseInputAsFresh() {
        let ahead = Self.now.addingTimeInterval(CalcInputFreshness.futureSkewTolerance + 60)
        var s = PumpState()
        s.insulinOnBoard = PumpValueDecayTests.read(1.4, at: ahead)
        s.bolusCalculator = PumpValueDecayTests.read(Self.calculator, at: ahead)
        #expect(s.insulinOnBoardIfFresh(thresholds: .standard, now: Self.now) == nil)
        #expect(s.bolusCalculatorIfFresh(thresholds: .standard, now: Self.now) == nil)
    }
}
