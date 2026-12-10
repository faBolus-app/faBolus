import Alerts
import Foundation
import MealDetection
import PumpScript
import Testing
import faBolusCore

@testable import PhoneApp

/// The phone's side of the missed-meal alert: off until turned on, addressed from the phone, and the bolus
/// screen filled only when the user turned pre-fill on. Nothing here doses.
@MainActor
@Suite struct MissedMealModelTests {
    func launched() async -> (Phone, AppModel) {
        let phone = Phone()
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        return (phone, model)
    }

    func turnOn(_ model: AppModel) async {
        var policy = await model.alertPolicy()
        policy.setOn(true, for: .missedMeal)
        await model.setAlertPolicy(policy)
    }

    func notice(_ model: AppModel) -> MissedMealNotice {
        MissedMealNotice(
            mealStart: model.now.addingTimeInterval(-40 * 60), estimatedCarbs: 35, fireDate: nil,
            expiresAt: model.now.addingTimeInterval(4 * 3600))
    }

    /// Shows a notice as the check would, and waits for the alert pipeline's snapshot to carry it.
    func show(_ notice: MissedMealNotice, on model: AppModel, _ phone: Phone) async {
        await model.alerts.missedMealChanged(notice)
        _ = await phone.until(model) { model.alertSnapshot?.missedMeal != nil }
    }

    @Test func itIsOffUntilTurnedOn() async {
        let (phone, model) = await launched()
        await model.checkMissedMeal()
        #expect(model.missedMealState == .off)
        await turnOn(model)
        await phone.settle(model)
        #expect(model.missedMealState != .off)
        await model.shutdown()
    }

    @Test func turnedOnWithoutThePumpsProfileItSaysWhy() async {
        let (phone, model) = await launched()
        await turnOn(model)
        await model.checkMissedMeal()
        if case .waiting = model.missedMealState {
        } else {
            Issue.record("expected the check to wait for an input, got \(model.missedMealState)")
        }
        await model.shutdown()
        // The phone's folder holds the model's store: it goes only after the model has stopped.
        withExtendedLifetime(phone) {}
    }

    @Test func ignoringItWithdrawsItAndOpensNothing() async {
        let (phone, model) = await launched()
        await turnOn(model)
        await show(notice(model), on: model, phone)
        await model.missedMealAddressed(openBolus: false)
        _ = await phone.until(model) { model.alertSnapshot?.missedMeal == nil }
        #expect(model.alertSnapshot?.active.contains { $0.category == .missedMeal } == false)
        #expect(!model.openBolusRequested && model.bolusPrefill == nil)
        await model.shutdown()
    }

    /// Bolus opens an empty bolus screen by default (owner, 2026-12-10).
    @Test func bolusOpensAnEmptyBolusScreenByDefault() async {
        let (phone, model) = await launched()
        await turnOn(model)
        await show(notice(model), on: model, phone)
        await model.missedMealAddressed(openBolus: true)
        #expect(model.openBolusRequested)
        #expect(model.bolusPrefill == nil)
        await model.shutdown()
    }

    @Test func withPrefillOnBolusCarriesTheEstimate() async {
        let (phone, model) = await launched()
        model.settings.missedMealPrefill = true
        await turnOn(model)
        await show(notice(model), on: model, phone)
        await model.missedMealAddressed(openBolus: true)
        #expect(model.bolusPrefill == .carbs(grams: 35))
        await model.shutdown()
    }

    /// Posts a notice now and stores one completed bolus a minute later, by the pump's history.
    func bolusAfterTheNotice(_ model: AppModel, _ phone: Phone, automatic: Bool) async throws {
        await turnOn(model)
        await show(notice(model), on: model, phone)
        model.missedMealRecord = MissedMealNotification(deliveryTime: model.now, carbAmount: 35)
        try model.historyStore?.ingestPumpHistory(
            glucose: [], boluses: [BolusMarker(date: model.now.addingTimeInterval(30), units: 1, bolusId: 77)],
            carbs: [],
            bolusDetails: [BolusDetail(bolusId: 77, automatic: automatic, carbGrams: 0)], sourceID: "pump",
            glucosePriority: 50)
        await phone.run(model, for: 60)
        await model.checkMissedMeal()
        await phone.settle(model)
    }

    /// The owner's rule: bolusing without touching the alert addresses it on the phone and the watch.
    @Test func aBolusGivenWhileItShowsWithdrawsIt() async throws {
        let (phone, model) = await launched()
        try await bolusAfterTheNotice(model, phone, automatic: false)
        #expect(model.alertSnapshot?.missedMeal == nil)
        await model.shutdown()
    }

    /// Control-IQ's own correction isn't the user answering it: the notice stays.
    @Test func controlIQsCorrectionLeavesIt() async throws {
        let (phone, model) = await launched()
        try await bolusAfterTheNotice(model, phone, automatic: true)
        #expect(model.alertSnapshot?.missedMeal != nil)
        await model.shutdown()
    }

    /// A pre-fill the bolus screen didn't take while its notice was current is never taken later.
    @Test func anExpiredPrefillIsNotTaken() async {
        let (phone, model) = await launched()
        model.settings.missedMealPrefill = true
        await turnOn(model)
        var short = notice(model)
        short.expiresAt = model.now.addingTimeInterval(120)
        await show(short, on: model, phone)
        await model.missedMealAddressed(openBolus: true)
        #expect(model.bolusPrefill != nil)
        await phone.run(model, for: 180)
        #expect(model.takeBolusPrefill() == nil)
        #expect(model.bolusPrefill == nil)
        await model.shutdown()
    }

    @Test func thePrefillSettingIsOffByDefaultAndSurvivesARelaunch() async {
        let phone = Phone()
        let first = await phone.launch()
        #expect(!first.settings.missedMealPrefill)
        first.settings.missedMealPrefill = true
        await first.shutdown()
        let second = await phone.launch()
        #expect(second.settings.missedMealPrefill)
        await second.shutdown()
    }

    /// The bolus screen takes the estimate only into an empty food field, and only in the form the pump's
    /// calculator takes now.
    @Test func theBolusScreenTakesThePrefillOnlyWhenItFits() async {
        let (phone, model) = await launched()
        let flow = BolusFlow(model: model)
        #expect(!flow.carbsOff)
        #expect(!flow.prefill(.foodUnits(2)), "units don't go in with carb entry on")
        #expect(flow.prefill(.carbs(grams: 34.6)))
        #expect(flow.carbsText == "35" && flow.mode == .carbs)
        flow.carbsText = "20"
        #expect(!flow.prefill(.carbs(grams: 50)), "what the user typed stays")
        #expect(flow.carbsText == "20")
        // Units typed count as dialed too: the pre-fill doesn't switch the screen to carbs over them.
        let unitsFlow = BolusFlow(model: model)
        unitsFlow.mode = .units
        unitsFlow.unitsText = "2.5"
        #expect(!unitsFlow.prefill(.carbs(grams: 35)))
        #expect(unitsFlow.mode == .units && unitsFlow.unitsText == "2.5" && unitsFlow.carbsText.isEmpty)
        await model.shutdown()
        withExtendedLifetime(phone) {}
    }
}
