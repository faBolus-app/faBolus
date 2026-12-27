import Foundation
import Testing

@testable import faBolusCore

/// What a composed dose keeps of its calculation, for the phone's own record of the bolus.
@Suite struct DoseCalculationRecordTests {
    typealias F = DoseFixtures

    /// 60 g at 10 g/U, and (180 - 110) / 40 less 0.5 U of active insulin.
    private func whole(overridden: Bool = false) -> BolusCalculation {
        BolusCalculation(
            glucose: 180, insulinOnBoard: 0.5, carbRatio: 10, correctionFactor: 40, targetMgdl: 110, foodUnits: 6,
            correctionUnits: 1.25, overridden: overridden, correctionDeclined: false, glucoseTyped: false)
    }

    @Test func aCalculatorDoseKeepsWhatItWasMadeFrom() throws {
        let phone = try #require(DoseComposer.composePhoneCorrecting(F.phone(F.cgmDose()), context: F.context()).dose)
        #expect(phone.calculation == whole())
        let watch = try #require(
            DoseComposer.composeRemote(F.remote(F.carbs(60, estimate: 7.25)), ledger: .init(), context: F.context())
                .dose)
        #expect(watch.calculation == whole())
    }

    /// The suggestion stays what the calculator gave, not the amount the user chose.
    @Test func aChangedAmountSaysSo() throws {
        let entry = F.phone(F.cgmDose(entered: 6.5))
        let dose = try #require(DoseComposer.composePhoneCorrecting(entry, context: F.context()).dose)
        #expect(dose.units == 6.5 && dose.calculation == whole(overridden: true))
    }

    @Test func aDeclinedCorrectionSaysSo() throws {
        let answer = PhoneDoseAnswers(correction: .init(mgdl: 180, apply: false, units: 6))
        let dose = try #require(
            DoseComposer.composePhone(F.phone(F.cgmDose(), answers: answer), context: F.context()).dose)
        #expect(dose.units == 6)
        #expect(
            dose.calculation
                == BolusCalculation(
                    insulinOnBoard: 0.5, carbRatio: 10, correctionFactor: 40, targetMgdl: 110, foodUnits: 6,
                    correctionUnits: 0, overridden: false, correctionDeclined: true))
    }

    @Test func aDoseDialedInUnitsKeepsNone() throws {
        #expect(DoseComposer.composePhone(F.phone(.units(2)), context: F.context()).dose?.calculation == nil)
        let watch = DoseComposer.composeRemote(F.remote(.units(2)), ledger: .init(), context: F.context()).dose
        #expect(watch != nil && watch?.calculation == nil)
    }

    /// With carbs off on the pump the food is entered in units, and no ratio was used.
    @Test func withCarbsOffThereIsNoRatio() throws {
        var pump = F.pump()
        pump.bolusCalculator?.value.carbEntryEnabled = false
        let amount = PhoneDoseEntry.Amount.calculator(
            food: .insulin(units: 3), glucose: .typed(mgdl: 180), recommendedUnits: 4.25, enteredUnits: 4.25)
        let dose = try #require(
            DoseComposer.composePhoneCorrecting(F.phone(amount), context: F.context(pump: pump)).dose)
        #expect(dose.calculation?.carbRatio == nil && dose.calculation?.foodUnits == 3)
        #expect(dose.calculation?.correctionFactor == 40)
        #expect(dose.calculation?.glucose == 180 && dose.calculation?.glucoseTyped == true)
    }
}
