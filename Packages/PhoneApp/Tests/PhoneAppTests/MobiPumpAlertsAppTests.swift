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

    /// As a screen opens: the time it counts reads from, once the read it asks for is in.
    func opened(_ phone: Phone, _ model: AppModel) async -> Date {
        let since = model.now
        await phone.driving(model) { await model.refreshPumpAlerts() }
        _ = await phone.until(model) {
            model.pumpAlertSettings(readSince: since) != nil && model.pumpReminders(readSince: since) != nil
        }
        return since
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
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(
                lowInsulinUnits: 25, autoOffEnabled: true, autoOffHours: 10, readSince: since)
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
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(
                lowInsulinUnits: 25, autoOffEnabled: true, autoOffHours: 10, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.autoOffNotSaved))
        #expect(await phone.until(model) { model.pump.pumpSettings?.value.lowInsulinThresholdUnits == 25 })
        #expect(model.pump.pumpSettings?.value.autoOffEnabled == false)
    }

    /// A value faBolus doesn't offer is never sent.
    @Test func anOutOfRangeLevelSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(
                lowInsulinUnits: 14, autoOffEnabled: true, autoOffHours: 10, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.notSentOutOfRange, sent: false))
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
    }

    /// A save faBolus holds back itself is never worded as the pump saying no: a second save of the pair while
    /// one is out says why nothing went.
    @Test func aSaveNotSentIsSaidApartFromARefusal() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var results: [PumpAlertsResult] = []
        await phone.driving(model) {
            async let first = model.savePumpAlarms(
                lowInsulinUnits: 25, autoOffEnabled: true, autoOffHours: 10, readSince: since)
            async let second = model.savePumpAlarms(
                lowInsulinUnits: 30, autoOffEnabled: true, autoOffHours: 10, readSince: since)
            results = await [first, second]
        }
        #expect(results.map(\.message).contains(PumpAlertsCopy.notSentHeld))
        #expect(!results.map(\.message).contains(PumpAlertsCopy.alarmsNotSaved))
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).count == 1)
    }

    /// A reminder that already matches what the pump has sends nothing, and says so.
    @Test func anUnchangedReminderSendsNothing() async {
        let (phone, model) = await connected(.mobi()) {
            $0.reminders[0] = (enabled: true, frequency: 15, start: 0, end: 0, days: 0)
        }
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.saveGlucoseReminder(
                .low, enabled: true, thresholdMgdl: 80, minutes: 15, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.notSentUnchanged, sent: false))
        #expect(phone.mock.pump.arrivals(of: SetBgReminderRequest.self).isEmpty)
    }

    /// The settings the app holds from before the screen opened (here, the read at connection) aren't saved
    /// from: Save writes Auto-Off every time, so an old reading would rewrite it with no one asked.
    @Test func aReadingFromBeforeTheScreenOpenedSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.pump.pumpSettings != nil)
        await phone.run(model, for: 5)
        let since = model.now
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(
                lowInsulinUnits: 25, autoOffEnabled: false, autoOffHours: 12, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.notSentNotRead, sent: false))
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetAutoOffAlertRequest.self).isEmpty)
    }

    @Test func aMealReminderIsSavedAndReadBack() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.saveMealReminder(
                index: 0, enabled: true, startMinute: 7 * 60, minutes: 120, days: PumpAlertRules.everyDay,
                readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: true, message: PumpAlertsCopy.reminderSaved))
        #expect(await phone.until(model) { model.pumpReminders?.mealBolus.first?.enabled == true })
        #expect(model.pumpReminders?.mealBolus.first?.mealWindow?.startMinute == 7 * 60)
    }

    @Test func theSiteReminderIsSaved() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 1200, readSince: since)
        }
        #expect(result.succeeded)
        #expect(await phone.until(model) { model.pumpReminders?.siteChange.enabled == true })
        #expect(model.siteReminderStartMinute == 1200)
    }

    @Test func aRefusedReminderIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.alertWriteStatus = 1 }
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 600, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.reminderNotSaved))
    }

    /// An Auto-Off write the pump never answers is said as unanswered, not as saved or refused.
    @Test func anUnansweredAutoOffIsSaid() async {
        let (phone, model) = await connected(.mobi()) {
            $0.answers[MessageKey(SetAutoOffAlertRequest.self)] = .silent
        }
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(
                lowInsulinUnits: 25, autoOffEnabled: true, autoOffHours: 10, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.unconfirmed))
    }

    @Test func readOnlySaysNothingWasSent() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        model.settings.phoneReadOnly = true
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 600, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.notSent, sent: false))
    }

    @Test func readOnlyStopsThem() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        model.settings.phoneReadOnly = true
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.savePumpAlarms(
                lowInsulinUnits: 25, autoOffEnabled: false, autoOffHours: 12, readSince: since)
        }
        #expect(!result.succeeded)
        await phone.driving(model) {
            result = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 600, readSince: since)
        }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetSiteChangeReminderRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersPumpAlerts && !model.canEditPumpAlerts)
        await phone.driving(model) {
            _ = await model.savePumpAlarms(
                lowInsulinUnits: 25, autoOffEnabled: false, autoOffHours: 12, readSince: .distantPast)
            _ = await model.saveSiteReminder(enabled: true, days: 2, minuteOfDay: 600, readSince: .distantPast)
        }
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetSiteChangeReminderRequest.self).isEmpty)
    }
}
