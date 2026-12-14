import Alerts
import Foundation
import PumpScript
import PumpSession
import StatusContent
import Testing
@testable import faBolusCore

@testable import PhoneApp

/// Tia mode on the phone: the setting, the bolus screen's carbs, the Live Activity's dial and the missed-meal
/// pre-fill all keep to odd grams.
@MainActor
@Suite struct TiaModeTests {
    @Test func theSettingSurvivesARelaunchAndStartsOff() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        #expect(!s.tiaMode)
        #expect(s.tiaModeRounding == .down)
        #expect(s.oddCarbs == nil)
        #expect(s.watchPreferences.oddCarbs == nil)
        s.tiaMode = true
        s.tiaModeRounding = .up
        let r = AppSettings(defaults: defaults)
        #expect(r.tiaMode)
        #expect(r.oddCarbs == OddCarbs(rounding: .up))
        #expect(r.watchPreferences.oddCarbs == OddCarbs(rounding: .up))
    }

    /// An even entry is dosed as the odd amount, said on the screen, and becomes it once the field is left.
    @Test func theBolusScreenDosesTheOddAmount() async {
        let phone = Phone()
        let model = await phone.launch()
        let flow = BolusFlow(model: model)
        flow.mode = .carbs
        flow.carbsText = "10"
        flow.carbsEdited()
        #expect(flow.food == .carbs(grams: 10), "Tia mode off: as typed")
        #expect(!flow.oddCarbsDiffer)

        model.settings.tiaMode = true
        #expect(flow.food == .carbs(grams: 9))
        #expect(flow.oddCarbsDiffer)
        model.settings.tiaModeRounding = .up
        #expect(flow.food == .carbs(grams: 11))
        flow.settleOddCarbs()
        #expect(flow.carbsText == "11")
        #expect(!flow.oddCarbsDiffer)

        // Zero is a correction only, untouched.
        flow.carbsText = "0"
        #expect(flow.food == .carbs(grams: 0))
        await model.shutdown()
    }

    @Test func theBolusScreensStepperDialsOddAmounts() async {
        let phone = Phone()
        let model = await phone.launch()
        model.settings.tiaMode = true
        model.settings.carbIncrement = 5
        let flow = BolusFlow(model: model)
        flow.mode = .carbs
        var dialed: [String] = []
        for _ in 0..<4 {
            flow.stepOddCarbs(up: true)
            dialed.append(flow.carbsText)
        }
        #expect(dialed == ["5", "9", "15", "19"])
        flow.stepOddCarbs(up: false)
        #expect(flow.carbsText == "15")
        await model.shutdown()
    }

    /// The pre-fill is the estimate in whole grams, made odd in Tia mode.
    @Test func thePrefillIsOddInTiaMode() async {
        let phone = Phone()
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        model.settings.missedMealPrefill = true
        let notice = MissedMealNotice(
            mealStart: model.now.addingTimeInterval(-40 * 60), estimatedCarbs: 40, fireDate: nil,
            expiresAt: model.now.addingTimeInterval(4 * 3600))
        #expect(model.missedMealPrefill(for: notice) == .carbs(grams: 40))
        model.settings.tiaMode = true
        #expect(model.missedMealPrefill(for: notice) == .carbs(grams: 39))
        model.settings.tiaModeRounding = .up
        #expect(model.missedMealPrefill(for: notice) == .carbs(grams: 41))
        await model.shutdown()
    }

    /// The Live Activity's coarse 10 g step in Tia mode, rounding down: 9, 19, 29, and back down to 19.
    @Test func theLiveActivityDialsOddAmounts() async {
        let phone = Phone()
        let activity = RecordingLiveActivity()
        let model = await phone.launch(liveActivity: activity)
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 12)
        model.settings.liveActivityEnabled = true
        model.settings.liveActivityBolusEnabled = true
        model.settings.tiaMode = true
        await phone.settle(model)

        func tap(_ action: LiveActivityAction) async {
            var drawn: String?
            if case .entry(let e) = model.liveActivityFlow.panel.view { drawn = e.position }
            let tap = LiveActivityTap(screen: model.liveActivityFlow.panel.screen, action: action, drawn: drawn)
            await phone.driving(model) { await model.liveActivityTapped(tap, unlocked: true) }
        }
        func value() -> String? {
            if case .entry(let e) = model.liveActivityFlow.panel.view { return e.value }
            return nil
        }
        await tap(.startBolus)
        if case .entry(let e) = model.liveActivityFlow.panel.view, e.mode != .carbs { await tap(.switchMode) }
        var dialed: [String?] = []
        for _ in 0..<3 {
            await tap(.adjust(up: true, coarse: true))
            dialed.append(value())
        }
        #expect(dialed == ["9 g", "19 g", "29 g"])
        await tap(.adjust(up: false, coarse: true))
        #expect(value() == "19 g")
        await model.shutdown()
    }
}
