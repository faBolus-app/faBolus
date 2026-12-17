import Foundation
import Testing
@testable import faBolusCore

/// Control-IQ settings' rules: Tandem's Mobi app's ranges (weight 20 to 440 whole pounds, total daily insulin 5 to
/// 200 whole units), its change mask from what differs from the pump's read, and its rule that turning Control-IQ on
/// needs a complete active profile. The pump's own refusal reasons are put in words, which Tandem's app never does.
@Suite struct ControlIQSettingsTests {
    private func profile(slot: Int, carbs: Bool = true, carbRatio: Double? = 10) -> PersonalProfile {
        PersonalProfile(
            profileID: slot + 1, slot: slot, name: "P\(slot)", insulinDurationMinutes: 300, carbEntryEnabled: carbs,
            segments: [
                .init(
                    startMinute: 0, basalUnitsPerHour: 0.8, carbRatio: carbRatio, targetMgdl: 110,
                    insulinSensitivity: 40)
            ])
    }

    private let pump = ControlIQSettings(enabled: false, weight: 150, weightUnitRaw: 1, totalDailyInsulin: 40)

    private func change(
        _ enabled: Bool, _ changes: ControlIQSettingsChange.Fields, weight: Int = 150, total: Int = 40
    ) -> ControlIQSettingsChange {
        ControlIQSettingsChange(enabled: enabled, weightPounds: weight, totalDailyInsulinUnits: total, changes: changes)
    }

    private func change(_ enabled: Bool, weight: Int = 150, total: Int = 40, pump: ControlIQSettings?)
        -> ControlIQSettingsChange
    {
        ControlIQSettingsChange(enabled: enabled, weightPounds: weight, totalDailyInsulinUnits: total, pump: pump)
    }

    /// The mask names only what differs from the pump's read, in the wire's bits; with nothing read it names all.
    @Test func theMaskNamesWhatChanged() {
        let weightOnly = change(false, weight: 160, pump: pump)
        #expect(weightOnly.changes == .weight && weightOnly.changes.rawValue == 2)
        let on = change(true, total: 45, pump: pump)
        #expect(on.changes.rawValue == 5 && on.turnsOn)
        #expect(change(false, pump: pump).isEmpty)
        let unread = change(false, pump: nil)
        #expect(unread.changes.rawValue == 7 && !unread.turnsOn)
    }

    /// Both values go out with every change, so both must be in range, even when only the switch changes.
    @Test func bothValuesMustBeInRange() {
        func values(_ weight: Int, _ total: Int) -> ControlIQSettingsChange {
            change(false, .enabled, weight: weight, total: total)
        }
        #expect(ControlIQ.check(values(20, 5), profiles: nil) == nil)
        #expect(ControlIQ.check(values(440, 200), profiles: nil) == nil)
        #expect(ControlIQ.check(values(19, 40), profiles: nil) == .weightOutOfRange)
        #expect(ControlIQ.check(values(441, 40), profiles: nil) == .weightOutOfRange)
        #expect(ControlIQ.check(values(150, 4), profiles: nil) == .totalDailyInsulinOutOfRange)
        #expect(ControlIQ.check(values(150, 201), profiles: nil) == .totalDailyInsulinOutOfRange)
        #expect(ControlIQ.check(change(false, []), profiles: nil) == .unchanged)
    }

    /// Turning on needs the profiles read and the active one complete: carbs on and every field in every segment.
    /// Another profile's gaps don't count, and nothing is asked of the profiles when it stays on or goes off.
    @Test func turningOnNeedsACompleteActiveProfile() {
        let on = change(true, .enabled)
        #expect(ControlIQ.check(on, profiles: nil) == .profilesNotRead)
        #expect(ControlIQ.check(on, profiles: []) == .activeProfileIncomplete)
        #expect(ControlIQ.check(on, profiles: [profile(slot: 0, carbs: false)]) == .activeProfileIncomplete)
        #expect(ControlIQ.check(on, profiles: [profile(slot: 0, carbRatio: nil)]) == .activeProfileIncomplete)
        #expect(ControlIQ.check(on, profiles: [profile(slot: 0), profile(slot: 1, carbs: false)]) == nil)
        #expect(ControlIQ.check(change(true, .weight, weight: 160), profiles: nil) == nil)
        #expect(ControlIQ.check(change(false, .enabled), profiles: nil) == nil)
    }

    /// 0 is the pump's "not set"; a weight it marks as kilograms is shown in pounds.
    @Test func thePumpsReadIsTakenInPounds() {
        #expect(pump.weightPounds == 150 && pump.totalDailyInsulinUnits == 40)
        let unset = ControlIQSettings(enabled: false, weight: 0, weightUnitRaw: 0, totalDailyInsulin: 0)
        #expect(unset.weightPounds == nil && unset.totalDailyInsulinUnits == nil)
        let kilograms = ControlIQSettings(enabled: true, weight: 70, weightUnitRaw: 2, totalDailyInsulin: 40)
        #expect(kilograms.weightPounds == 154)
        #expect(ControlIQ.kilogramsText(pounds: 154) == "69.9")
    }

    @Test func onlyWholeNumbersAreTaken() {
        #expect(ControlIQ.wholeNumber("150") == 150)
        #expect(ControlIQ.wholeNumber(" 42 ") == 42)
        for text in ["", "15.5", "-20", "abc", "١٥٠", "12345"] {
            #expect(ControlIQ.wholeNumber(text) == nil, "\(text)")
        }
    }

    /// Each reason the pump names is said; a bit faBolus doesn't know is said too, never dropped.
    @Test func thePumpsReasonsAreSaid() {
        let words = ControlIQSettingsCopy.pumpRefused([.tempRateActive, .weightMissing])
        #expect(words == "The pump didn't save it because no weight is set; a temp rate is running.")
        let unknown = ControlIQSettingsCopy.pumpRefused(ControlIQPumpRefusal(rawValue: 1 << 12))
        #expect(unknown.contains("4096"))
        #expect(ControlIQSettingsCopy.pumpRefused([]) == ControlIQSettingsCopy.notSaved)
    }

    @Test func theSavedWordsNameWhatThePumpReports() {
        let on = ControlIQSettings(enabled: true, weight: 154, weightUnitRaw: 1, totalDailyInsulin: 42)
        #expect(
            ControlIQSettingsCopy.saved(on) == "Saved. The pump reports Control-IQ on, with 154 lb and 42 U a day.")
        #expect(ControlIQSettingsCopy.saved(pump) == "Saved. The pump reports Control-IQ off.")
        #expect(ControlIQSettingsCopy.saved(nil) == ControlIQSettingsCopy.savedNotRead)
        #expect(ControlIQSettingsCopy.refusal(.unchanged) == nil)
    }
}
