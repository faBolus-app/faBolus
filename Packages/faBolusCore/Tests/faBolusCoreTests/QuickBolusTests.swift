import Foundation
import Testing
@testable import faBolusCore

/// Quick bolus settings' rules: Tandem's Mobi app's steps (0.5, 1, 2 or 5 U; 2, 5, 10 or 15 g), its change mask
/// from what differs from the pump's read, and its rule that grams need a carb ratio in the segment of the active
/// profile running now. Where Tandem's app finds no such segment and sends anyway, this refuses.
@Suite struct QuickBolusTests {
    private let pump = QuickBolusSettings(
        enabled: false, increment: .units, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 2000)

    private func change(
        _ enabled: Bool, _ increment: QuickBolusIncrement, units: Int = 500, carbs: Int = 2000,
        pump: QuickBolusSettings?
    ) -> QuickBolusChange {
        QuickBolusChange(
            enabled: enabled, increment: increment, unitsIncrementMilliunits: units, carbsIncrementMilligrams: carbs,
            pump: pump)
    }

    private let midnight = InsulinDeliveryProfile.Segment(
        startMinute: 0, basalUnitsPerHour: 0.8, carbRatio: 10, targetMgdl: 110, insulinSensitivity: 40)

    /// The active profile (slot 0) with a carb ratio from midnight and none from 08:00 (480).
    private func profiles(carbRatioAfterEight: Double? = nil) -> [PersonalProfile] {
        [
            PersonalProfile(
                profileID: 1, slot: 0, name: "A", insulinDurationMinutes: 300, carbEntryEnabled: true,
                segments: [
                    midnight,
                    .init(
                        startMinute: 480, basalUnitsPerHour: 0.9, carbRatio: carbRatioAfterEight, targetMgdl: 110,
                        insulinSensitivity: 40)
                ]),
            PersonalProfile(
                profileID: 2, slot: 1, name: "B", insulinDurationMinutes: 300, carbEntryEnabled: true,
                segments: [midnight])
        ]
    }

    /// The mask names each field that differs from the pump's read, in the wire's bits; with nothing read, all.
    @Test func theMaskNamesWhatChanged() {
        #expect(change(true, .units, pump: pump).changes.rawValue == 1)
        #expect(change(false, .grams, pump: pump).changes.rawValue == 2)
        #expect(change(false, .units, units: 2000, pump: pump).changes.rawValue == 4)
        #expect(change(true, .grams, carbs: 10_000, pump: pump).changes.rawValue == 1 | 2 | 8)
        #expect(change(false, .units, pump: pump).isEmpty)
        #expect(change(false, .units, pump: nil).changes == .all)
    }

    /// Only Tandem's steps are sent, the unused one included, as both go out with every change.
    @Test func onlyTheOfferedStepsAreSent() {
        for units in QuickBolus.unitsChoicesMilliunits {
            let step = change(true, .units, units: units, pump: pump)
            #expect(QuickBolus.check(step, profiles: nil, pumpMinute: nil) == nil)
        }
        #expect(
            QuickBolus.check(change(true, .units, units: 750, pump: pump), profiles: nil, pumpMinute: nil)
                == .stepNotOffered)
        #expect(
            QuickBolus.check(change(true, .units, carbs: 3000, pump: pump), profiles: nil, pumpMinute: nil)
                == .stepNotOffered)
        #expect(QuickBolus.check(change(false, .units, pump: pump), profiles: nil, pumpMinute: nil) == .unchanged)
    }

    /// A step the pump holds outside Tandem's choices is listed as the pump has it, marked, and never swapped for a
    /// listed one; a change that leaves it alone can't be sent, as TandemKit won't send it back, and one that sets
    /// it to a listed step can.
    @Test func aStepThePumpHoldsIsShownButNeverSentBack() {
        let held = QuickBolusSettings(
            enabled: true, increment: .units, unitsIncrementMilliunits: 750, carbsIncrementMilligrams: 3000)
        #expect(QuickBolus.choices(.units, holding: held) == [500, 750, 1000, 2000, 5000])
        #expect(QuickBolus.choices(.grams, holding: held) == [2000, 3000, 5000, 10_000, 15_000])
        #expect(QuickBolus.choices(.units, holding: pump) == QuickBolus.unitsChoicesMilliunits)
        #expect(QuickBolus.choices(.units, holding: nil) == QuickBolus.unitsChoicesMilliunits)
        #expect(QuickBolus.choiceText(.units, 750) == "0.75 U (the pump's own)")
        #expect(QuickBolus.choiceText(.grams, 5000) == "5 g")

        let offOnly = change(false, .units, units: 750, carbs: 3000, pump: held)
        #expect(offOnly.changes == .enabled)
        #expect(QuickBolus.heldStep(offOnly) == .units)
        #expect(QuickBolus.check(offOnly, profiles: nil, pumpMinute: nil) == .stepHeld(.units))
        let unitsSet = change(true, .units, units: 1000, carbs: 3000, pump: held)
        #expect(QuickBolus.check(unitsSet, profiles: nil, pumpMinute: nil) == .stepHeld(.grams))
        let bothSet = change(true, .units, units: 1000, carbs: 5000, pump: held)
        #expect(bothSet.changes == [.unitsStep, .carbsStep])
        #expect(QuickBolus.check(bothSet, profiles: nil, pumpMinute: nil) == nil)
        // Nothing changed is still nothing to send, whatever the pump holds.
        let none = change(true, .units, units: 750, carbs: 3000, pump: held)
        #expect(QuickBolus.check(none, profiles: nil, pumpMinute: nil) == .unchanged)
        #expect(QuickBolusCopy.refusal(.stepHeld(.units))?.contains("Nothing was sent") == true)
        #expect(QuickBolusCopy.refusal(.stepHeld(.grams))?.contains("carbs step") == true)
    }

    /// Grams need the profiles and the pump's minute, and a carb ratio in the active profile's segment running then.
    /// Another profile's segments don't count.
    @Test func gramsNeedACarbRatioInTheActiveSegment() {
        let grams = change(true, .grams, carbs: 5000, pump: pump)
        #expect(QuickBolus.check(grams, profiles: nil, pumpMinute: 60) == .activeSegmentNotRead)
        #expect(QuickBolus.check(grams, profiles: profiles(), pumpMinute: nil) == .activeSegmentNotRead)
        #expect(QuickBolus.check(grams, profiles: profiles(), pumpMinute: 60) == nil)
        #expect(QuickBolus.check(grams, profiles: profiles(), pumpMinute: 480) == .carbRatioMissing)
        #expect(QuickBolus.check(grams, profiles: profiles(carbRatioAfterEight: 12), pumpMinute: 480) == nil)
        #expect(QuickBolus.check(grams, profiles: [], pumpMinute: 60) == .carbRatioMissing)
    }

    /// Units, or grams with the button off, ask nothing of the profiles.
    @Test func unitsAndOffAskNothingOfTheProfiles() {
        #expect(QuickBolus.check(change(true, .units, pump: pump), profiles: nil, pumpMinute: nil) == nil)
        let on = QuickBolusSettings(
            enabled: true, increment: .grams, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 2000)
        #expect(QuickBolus.check(change(false, .grams, pump: on), profiles: nil, pumpMinute: nil) == nil)
    }

    @Test func thePumpsMinuteOfDay() {
        #expect(QuickBolus.pumpMinuteOfDay(pumpTime: 0) == 0)
        #expect(QuickBolus.pumpMinuteOfDay(pumpTime: 86_400 * 3 + 8 * 3600 + 59) == 480)
    }

    @Test func theSavedWordsNameWhatThePumpReports() {
        let on = QuickBolusSettings(
            enabled: true, increment: .units, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 2000)
        #expect(QuickBolusCopy.saved(on) == "Saved. The pump reports quick bolus on, adding 0.5 U a press.")
        var grams = on
        grams.increment = .grams
        grams.carbsIncrementMilligrams = 15_000
        #expect(QuickBolusCopy.saved(grams) == "Saved. The pump reports quick bolus on, adding 15 g a press.")
        #expect(QuickBolusCopy.saved(pump) == "Saved. The pump reports quick bolus off.")
        #expect(QuickBolusCopy.refusal(.unchanged) == nil)
        #expect(QuickBolusCopy.refusal(.busy)?.contains("Nothing was sent") == true)
    }

    /// The row that opens the screen says off, or the step a press adds.
    @Test func theSummaryNamesTheStepInUse() {
        #expect(QuickBolusCopy.summary(pump) == QuickBolusCopy.off)
        let grams = QuickBolusSettings(
            enabled: true, increment: .grams, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 10_000)
        #expect(QuickBolusCopy.summary(grams) == "10 g a press")
    }
}
