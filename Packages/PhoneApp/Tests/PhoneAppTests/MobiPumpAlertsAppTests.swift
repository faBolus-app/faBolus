import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The pump's alerts and reminders, through the app: offered on a pump with no screen, sent through the policy,
/// and shown as the pump reports them afterwards. A t:slim is offered none.
@MainActor
@Suite struct MobiPumpAlertsAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    @Test func aMobiOffersThemAndReadsTheReminders() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.offersPumpAlerts && model.canEditPumpAlerts)
        await phone.driving(model) { await model.refreshPumpAlerts() }
        #expect(await phone.until(model) { model.pumpReminders != nil })
        #expect(model.pumpReminders?.siteChangeDays == 3)
    }

    @Test func theAlarmsAreSavedAndTheirReadShows() async {
        let (phone, model) = await connected(.mobi())
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(lowInsulinUnits: 25, autoOffEnabled: true, autoOffHours: 10)
        }
        #expect(result == PumpAlertsResult(succeeded: true, message: PumpAlertsCopy.alarmsSaved))
        #expect(
            await phone.until(model) {
                model.pump.pumpSettings?.value
                    == PumpUserSettings(lowInsulinThresholdUnits: 25, autoOffEnabled: true, autoOffHours: 10)
            })
    }

    /// The pump took the low-insulin level but not Auto-Off: the user is told which.
    @Test func aRefusedAutoOffIsSaidApart() async {
        let (phone, model) = await connected(.mobi()) { $0.autoOffWriteStatus = 1 }
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(lowInsulinUnits: 25, autoOffEnabled: true, autoOffHours: 10)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.autoOffNotSaved))
        #expect(await phone.until(model) { model.pump.pumpSettings?.value.lowInsulinThresholdUnits == 25 })
        #expect(model.pump.pumpSettings?.value.autoOffEnabled == false)
    }

    /// A value Tandem's Mobi app wouldn't offer is never sent.
    @Test func anOutOfRangeLevelSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(lowInsulinUnits: 14, autoOffEnabled: true, autoOffHours: 10)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.alarmsNotSaved))
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
    }

    @Test func aMealReminderIsSavedAndReadBack() async {
        let (phone, model) = await connected(.mobi())
        await phone.driving(model) { await model.refreshPumpAlerts() }
        _ = await phone.until(model) { model.pumpReminders != nil }
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.saveMealReminder(
                index: 0, enabled: true, startMinute: 7 * 60, minutes: 120, days: PumpAlertRules.everyDay)
        }
        #expect(result == PumpAlertsResult(succeeded: true, message: PumpAlertsCopy.reminderSaved))
        #expect(await phone.until(model) { model.pumpReminders?.mealBolus.first?.enabled == true })
        #expect(model.pumpReminders?.mealBolus.first?.mealWindow?.startMinute == 7 * 60)
    }

    @Test func theSiteReminderIsSaved() async {
        let (phone, model) = await connected(.mobi())
        await phone.driving(model) { await model.refreshPumpAlerts() }
        _ = await phone.until(model) { model.pumpReminders != nil }
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 1200) }
        #expect(result.succeeded)
        #expect(await phone.until(model) { model.pumpReminders?.siteChange.enabled == true })
        #expect(model.siteReminderStartMinute == 1200)
    }

    @Test func aRefusedReminderIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.alertWriteStatus = 1 }
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 600) }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.reminderNotSaved))
    }

    @Test func readOnlyStopsThem() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(lowInsulinUnits: 25, autoOffEnabled: false, autoOffHours: 12)
        }
        #expect(!result.succeeded)
        await phone.driving(model) { result = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 600) }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetSiteChangeReminderRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersPumpAlerts && !model.canEditPumpAlerts)
        await phone.driving(model) {
            _ = await model.savePumpAlarms(lowInsulinUnits: 25, autoOffEnabled: false, autoOffHours: 12)
            _ = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 600)
        }
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetSiteChangeReminderRequest.self).isEmpty)
    }
}
