import Foundation
import Testing

@testable import faBolusCore

/// Tia mode: odd carb amounts only, as stepped, as typed, and as the composer takes them.
@Suite struct OddCarbsTests {
    typealias F = DoseFixtures

    private let down = OddCarbs(rounding: .down)
    private let up = OddCarbs(rounding: .up)

    // MARK: - The rule

    @Test func evenAmountsMoveAGramTheChosenWay() {
        #expect(down.apply(10) == 9)
        #expect(up.apply(10) == 11)
        #expect(down.apply(9) == 9)
        #expect(up.apply(9) == 9)
    }

    /// Zero is no carbs (a correction only), and 2 rounding down is 1, never no carbs.
    @Test func zeroStaysAndTwoNeverRoundsToZero() {
        #expect(down.apply(0) == 0)
        #expect(up.apply(0) == 0)
        #expect(down.apply(2) == 1)
    }

    /// An even amount at the most a dial takes rounds down whatever the setting.
    @Test func roundingUpNeverPassesTheMax() {
        #expect(up.apply(200, max: 200) == 199)
        #expect(up.apply(198, max: 199) == 199)
    }

    @Test func acceptsZeroAndWholeOddGramsOnly() {
        #expect(OddCarbs.accepts(0))
        #expect(OddCarbs.accepts(1))
        #expect(OddCarbs.accepts(45))
        #expect(!OddCarbs.accepts(10))
        #expect(!OddCarbs.accepts(11.5))
        #expect(!OddCarbs.accepts(-1))
        #expect(!OddCarbs.accepts(.nan))
        #expect(!OddCarbs.accepts(.infinity))
    }

    // MARK: - Stepping

    private func walk(_ odd: OddCarbs, step: Int, max: Int = 999, count: Int) -> [Int] {
        var grams = 0
        var out: [Int] = []
        for _ in 0..<count {
            grams = odd.step(from: grams, by: step, up: true, max: max)
            out.append(grams)
        }
        return out
    }

    @Test func aFiveGramStepDialsTheMultiplesMadeOdd() {
        #expect(walk(down, step: 5, count: 4) == [5, 9, 15, 19])
        #expect(walk(up, step: 5, count: 4) == [5, 11, 15, 21])
    }

    @Test func aOneGramStepDialsEveryOddAmount() {
        #expect(walk(down, step: 1, count: 4) == [1, 3, 5, 7])
        #expect(walk(up, step: 1, count: 4) == [1, 3, 5, 7])
    }

    @Test func steppingDownRetracesTheSameAmountsToZero() {
        var grams = 19
        var out: [Int] = []
        for _ in 0..<5 {
            grams = down.step(from: grams, by: 5, up: false, max: 999)
            out.append(grams)
        }
        #expect(out == [15, 9, 5, 0, 0])
    }

    /// An even amount from before Tia mode was turned on steps onto the odd ones either way.
    @Test func anEvenStartStepsOntoOddAmounts() {
        #expect(down.step(from: 10, by: 5, up: true, max: 999) == 15)
        #expect(down.step(from: 10, by: 5, up: false, max: 999) == 9)
        #expect(up.step(from: 10, by: 5, up: false, max: 999) == 5)
    }

    /// The Live Activity's dial stops at 200 g: Tia mode stops at 199, and goes no further.
    @Test func steppingUpStopsAtTheLargestOddAmountWithinTheMax() {
        #expect(down.step(from: 195, by: 15, up: true, max: 200) == 199)
        #expect(down.step(from: 199, by: 15, up: true, max: 200) == 199)
        #expect(up.step(from: 199, by: 10, up: false, max: 200) == 191)
    }

    // MARK: - The composer

    private func context(_ odd: OddCarbs?) -> DoseContext {
        var context = F.context()
        context.oddCarbs = odd
        return context
    }

    @Test func aRemoteEvenAmountIsRefusedInTiaMode() {
        let decision = DoseComposer.composeRemote(
            F.remote(F.carbs(60, estimate: 7.25)), ledger: .init(), context: context(down))
        #expect(decision == .refused(.carbsNotOdd))
    }

    /// 61 g at 180 mg/dL: 6.10 + 1.75 − 0.50 = 7.35 U.
    @Test func aRemoteOddAmountIsDosedInTiaMode() throws {
        let decision = DoseComposer.composeRemote(
            F.remote(F.carbs(61, estimate: 7.35)), ledger: .init(), context: context(down))
        let dose = try #require(decision.dose)
        #expect(dose.request.carbsGrams == 61)
        #expect(dose.units == 7.35)
    }

    @Test func aRemoteEvenAmountIsDosedWithTiaModeOff() throws {
        let decision = DoseComposer.composeRemote(
            F.remote(F.carbs(60, estimate: 7.25)), ledger: .init(), context: context(nil))
        #expect(try #require(decision.dose).request.carbsGrams == 60)
    }

    /// No carbs is a correction only, which Tia mode leaves alone.
    @Test func aCorrectionOnlyIsNotRefusedInTiaMode() {
        let decision = DoseComposer.composeRemote(
            F.remote(F.carbs(0, estimate: 1.25)), ledger: .init(), context: context(down))
        #expect(decision != .refused(.carbsNotOdd))
    }

    @Test func aPhoneEvenAmountIsRefusedInTiaMode() {
        let decision = DoseComposer.composePhone(F.phone(F.cgmDose()), context: context(up))
        #expect(decision == .refused(.carbsNotOdd))
    }

    @Test func aPhoneOddAmountIsNotRefusedInTiaMode() {
        let decision = DoseComposer.composePhone(
            F.phone(F.cgmDose(carbs: 61, recommended: 7.35, entered: 7.35)), context: context(up))
        #expect(decision != .refused(.carbsNotOdd))
    }

    /// Food entered as insulin units (carbs off on the pump) has no grams for Tia mode to judge.
    @Test func foodAsInsulinIsNotJudged() {
        #expect(DoseComposer.oddCarbsRefusal(.insulin(units: 2), context: context(down)) == nil)
    }
}
