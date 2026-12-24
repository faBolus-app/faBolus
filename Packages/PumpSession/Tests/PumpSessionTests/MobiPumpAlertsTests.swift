import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The pump's alerts and reminders set from the phone, on a pump with no screen: the bytes, the order and the
/// masks, the pump's answer deciding how it went, and the setting read again after each write. A t:slim is sent
/// none.
@MainActor
@Suite struct MobiPumpAlertsTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func alarms(_ rig: Rig, low: Int, autoOff: Bool, hours: Int) async -> PumpAlarmsSave? {
        guard let change = PumpAlarmsChange(lowInsulinUnits: low, autoOffEnabled: autoOff, autoOffHours: hours) else {
            return nil
        }
        let session = rig.session
        return await rig.run(upTo: 300) { await session.savePumpAlarms(change) }
    }

    func reminders(_ rig: Rig) async -> PumpReminders? {
        let session = rig.session
        await session.readPumpAlerts()
        await rig.settle()
        return await session.state.reminders?.value
    }

    /// Low insulin goes first (one byte), then Auto-Off in hours with both fields marked, and the settings are read
    /// back so the screen shows what the pump holds.
    @Test func lowInsulinThenAutoOffAndTheSettingsAreReadBack() async {
        let rig = await heldRig()
        let before = rig.pump.arrivals(of: PumpSettingsRequest.self).count
        let result = await alarms(rig, low: 30, autoOff: true, hours: 8)
        #expect(result == PumpAlarmsSave(lowInsulin: .accepted, autoOff: .accepted))
        #expect(rig.pump.arrivals(of: SetLowInsulinAlertRequest.self).map(\.cargo) == [[30]])
        #expect(rig.pump.arrivals(of: SetAutoOffAlertRequest.self).map(\.cargo) == [[1, 8, 0, 3]])
        await rig.settle()
        #expect(rig.pump.arrivals(of: PumpSettingsRequest.self).count > before)
        let settings = await rig.session.state.pumpSettings?.value
        #expect(settings == PumpUserSettings(lowInsulinThresholdUnits: 30, autoOffEnabled: true, autoOffHours: 8))
    }

    /// Auto-Off isn't sent once the pump refuses the low-insulin level.
    @Test func aRefusedLowInsulinLevelSendsNoAutoOff() async {
        let rig = await heldRig { $0.alertWriteStatus = 1 }
        let result = await alarms(rig, low: 30, autoOff: true, hours: 8)
        #expect(result == PumpAlarmsSave(lowInsulin: .refused, autoOff: .notSent))
        #expect(rig.pump.arrivals(of: SetAutoOffAlertRequest.self).isEmpty)
        #expect(rig.pump.lowInsulinAlertUnits == 20)
    }

    /// The low and high reminders send their type (1 low, 0 high), the level and the minutes, with the mask of what
    /// changed; the reminders are read back, as the pump holds them.
    @Test func aGlucoseReminderIsSentAndReadBack() async {
        let rig = await heldRig()
        let current = await reminders(rig)
        #expect(current?.lowGlucoseMgdl == 80)
        guard
            let change = PumpGlucoseReminderChange(
                kind: .low, enabled: true, thresholdMgdl: 90, minutes: 15, current: current)
        else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveGlucoseReminder(change) } == .accepted)
        #expect(rig.pump.arrivals(of: SetBgReminderRequest.self).map(\.cargo) == [[1, 1, 90, 0, 15, 0, 0, 0, 7]])
        await rig.settle()
        let read = await rig.session.state.reminders?.value
        #expect(read?.lowGlucoseMgdl == 90 && read?.lowGlucose.enabled == true && read?.lowGlucose.frequency == 15)
    }

    /// The after-bolus reminder sends type 2, no level, and mask 5.
    @Test func theAfterBolusReminderSendsNoLevel() async {
        let rig = await heldRig()
        let current = await reminders(rig)
        guard
            let change = PumpGlucoseReminderChange(
                kind: .afterBolus, enabled: true, thresholdMgdl: nil, minutes: 120, current: current)
        else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveGlucoseReminder(change) } == .accepted)
        #expect(rig.pump.arrivals(of: SetBgReminderRequest.self).map(\.cargo) == [[2, 1, 0, 0, 120, 0, 0, 0, 5]])
    }

    /// A meal-bolus reminder's window runs past midnight: the end is the start plus its length, wrapped.
    @Test func aMealReminderIsSentWithItsWindowAndDays() async {
        let rig = await heldRig()
        guard
            let change = PumpMealReminderChange(
                index: 2, enabled: true, startMinute: 23 * 60, minutes: 90, days: 0x1F, current: nil)
        else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveMealReminder(change) } == .accepted)
        // 1380 = 0x0564 and 30 = 0x001E: 11 PM until 12:30 AM, Monday to Friday, every field marked.
        #expect(
            rig.pump.arrivals(of: SetMissedMealBolusReminderRequest.self).map(\.cargo) == [
                [2, 1, 0x64, 0x05, 30, 0, 0x1F, 0x0F]
            ])
        await rig.settle()
        let read = await rig.session.state.reminders?.value
        #expect(read?.mealBolus[2].mealWindow?.startMinute == 23 * 60)
        #expect(read?.mealBolus[2].mealWindow?.minutes == 90)
    }

    /// The site change reminder sends its days and its time of day as four bytes, every field marked.
    @Test func theSiteReminderIsSentAndReadBack() async {
        let rig = await heldRig()
        guard let change = PumpSiteReminderChange(enabled: true, days: 2, minuteOfDay: 19 * 60 + 30) else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveSiteReminder(change) } == .accepted)
        // 1170 = 0x0492.
        #expect(rig.pump.arrivals(of: SetSiteChangeReminderRequest.self).map(\.cargo) == [[1, 2, 0x92, 0x04, 0, 0, 7]])
        await rig.settle()
        let read = await rig.session.state.reminders?.value
        #expect(read?.siteChangeDays == 2 && read?.siteChange.enabled == true && read?.siteChange.frequency == 1170)
    }

    @Test func aRefusedReminderIsRefused() async {
        let rig = await heldRig { $0.alertWriteStatus = 1 }
        guard let change = PumpSiteReminderChange(enabled: true, days: 2, minuteOfDay: 600) else { return }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveSiteReminder(change) } == .refused)
        #expect(rig.pump.siteChangeDays == 3)
    }

    /// An empty reply to any of the five writes is never a save: TandemKit fails it closed, so it ends refused or
    /// unconfirmed, and nothing after it is sent as if it had been taken.
    @Test func anEmptyReplyIsRefused() async {
        // The link takes an empty reply for no answer, so nothing says the pump refused it either.
        let notTaken: Set<PumpWriteOutcome> = [.unconfirmed]
        let low = await heldRig { $0.answers[MessageKey(SetLowInsulinAlertRequest.self)] = .cargo([]) }
        let lowSave = await alarms(low, low: 30, autoOff: true, hours: 8)
        #expect(lowSave.map { notTaken.contains($0.lowInsulin) && $0.autoOff == .notSent } == true)
        #expect(low.pump.arrivals(of: SetAutoOffAlertRequest.self).isEmpty)

        let autoOff = await heldRig { $0.answers[MessageKey(SetAutoOffAlertRequest.self)] = .cargo([]) }
        let autoOffSave = await alarms(autoOff, low: 30, autoOff: true, hours: 8)
        #expect(autoOffSave.map { $0.lowInsulin == .accepted && notTaken.contains($0.autoOff) } == true)

        let glucose = await heldRig { $0.answers[MessageKey(SetBgReminderRequest.self)] = .cargo([]) }
        if let change = PumpGlucoseReminderChange(
            kind: .afterBolus, enabled: true, thresholdMgdl: nil, minutes: 120, current: nil)
        {
            let session = glucose.session
            let outcome = await glucose.run(upTo: 30) { await session.saveGlucoseReminder(change) }
            #expect(outcome.map(notTaken.contains) == true)
        }

        let meal = await heldRig { $0.answers[MessageKey(SetMissedMealBolusReminderRequest.self)] = .cargo([]) }
        if let change = PumpMealReminderChange(
            index: 0, enabled: true, startMinute: 7 * 60, minutes: 60, days: 0x7F, current: nil)
        {
            let session = meal.session
            let outcome = await meal.run(upTo: 30) { await session.saveMealReminder(change) }
            #expect(outcome.map(notTaken.contains) == true)
        }

        let site = await heldRig { $0.answers[MessageKey(SetSiteChangeReminderRequest.self)] = .cargo([]) }
        if let change = PumpSiteReminderChange(enabled: true, days: 2, minuteOfDay: 600) {
            let session = site.session
            let outcome = await site.run(upTo: 30) { await session.saveSiteReminder(change) }
            #expect(outcome.map(notTaken.contains) == true)
        }
    }

    /// An Auto-Off write the pump never answers is unconfirmed, and the settings are read again to see what it has.
    @Test func anUnansweredAutoOffIsUnconfirmed() async {
        let rig = await heldRig { $0.answers[MessageKey(SetAutoOffAlertRequest.self)] = .silent }
        let before = rig.pump.arrivals(of: PumpSettingsRequest.self).count
        #expect(
            await alarms(rig, low: 30, autoOff: true, hours: 8)
                == PumpAlarmsSave(lowInsulin: .accepted, autoOff: .unconfirmed))
        await rig.settle()
        #expect(rig.pump.arrivals(of: PumpSettingsRequest.self).count > before)
    }

    /// An op-77 with the undefined code says nothing sure: the reminder is unconfirmed, not refused, and read again.
    @Test func anUndefinedErrorIsUnconfirmed() async {
        let rig = await heldRig {
            $0.answers[MessageKey(SetSiteChangeReminderRequest.self)] = .error(code: 0, drops: false)
        }
        guard let change = PumpSiteReminderChange(enabled: true, days: 2, minuteOfDay: 600) else { return }
        let before = rig.pump.arrivals(of: RemindersRequest.self).count
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveSiteReminder(change) } == .unconfirmed)
        await rig.settle()
        #expect(rig.pump.arrivals(of: RemindersRequest.self).count > before)
    }

    /// A second save of the pair while one is out isn't sent: the pump never holds one save's level with the
    /// other's Auto-Off.
    @Test func aSecondAlarmsSaveWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        guard let first = PumpAlarmsChange(lowInsulinUnits: 25, autoOffEnabled: true, autoOffHours: 8),
            let second = PumpAlarmsChange(lowInsulinUnits: 30, autoOffEnabled: false, autoOffHours: 12)
        else { return }
        let session = rig.session
        let saves = await rig.run(upTo: 30) {
            async let one = session.savePumpAlarms(first)
            async let two = session.savePumpAlarms(second)
            return await [one, two]
        }
        #expect(saves?.filter { $0 == .notSent }.count == 1)
        #expect(rig.pump.arrivals(of: SetLowInsulinAlertRequest.self).count == 1)
        #expect(rig.pump.arrivals(of: SetAutoOffAlertRequest.self).count == 1)
    }

    func extendedBolus() -> ComposedDose {
        ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
    }

    /// While an extended bolus's later part is followed, none of the five writes is sent.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = await heldRig()
        guard case .started = await rig.session.deliver(extendedBolus()) else {
            Issue.record("the extended bolus must start")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        #expect(await alarms(rig, low: 30, autoOff: true, hours: 8) == .notSent)
        if let change = PumpSiteReminderChange(enabled: true, days: 2, minuteOfDay: 600) {
            let session = rig.session
            #expect(await rig.run(upTo: 30) { await session.saveSiteReminder(change) } == .notSent)
        }
        #expect(rig.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetAutoOffAlertRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetSiteChangeReminderRequest.self).isEmpty)
    }

    /// A bolus that starts while the low insulin level is out keeps Auto-Off, a write that can stop insulin, from
    /// going after it.
    @Test func aBolusStartingAfterTheLevelKeepsAutoOffBack() async {
        let rig = await heldRig()
        await rig.settle()
        // The level's reply comes late, so the bolus begins between the two writes.
        rig.pump.nextAnswers[MessageKey(SetLowInsulinAlertRequest.self)] = [.late(seconds: 3)]
        guard let change = PumpAlarmsChange(lowInsulinUnits: 30, autoOffEnabled: true, autoOffHours: 8) else { return }
        let session = rig.session
        let save = Task { await session.savePumpAlarms(change) }
        for _ in 0..<40 where rig.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty { await rig.settle() }
        let delivery = Task { await session.deliver(extendedBolus()) }
        await rig.run(for: 30, step: 1)
        guard case .started = await rig.value(of: delivery) else {
            Issue.record("the extended bolus must start")
            return
        }
        #expect(await rig.value(of: save) == PumpAlarmsSave(lowInsulin: .accepted, autoOff: .notSent))
        #expect(rig.pump.arrivals(of: SetAutoOffAlertRequest.self).isEmpty)
    }

    /// A t:slim's alerts and reminders are on its own screen: faBolus sends it none, and reads none.
    @Test func aTslimIsSentNone() async {
        let rig = await heldRig(.tslim)
        #expect(await alarms(rig, low: 30, autoOff: true, hours: 8) == .notSent)
        let session = rig.session
        if let change = PumpSiteReminderChange(enabled: true, days: 2, minuteOfDay: 600) {
            #expect(await rig.run(upTo: 30) { await session.saveSiteReminder(change) } == .notSent)
        }
        #expect(await reminders(rig) == nil)
        #expect(rig.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetSiteChangeReminderRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: RemindersRequest.self).isEmpty)
    }

    /// Were an empty reply to reach the session, or one TandemKit doesn't call accepted, it wouldn't count as taken.
    @Test func aReplyWithNoStatusIsntTaken() {
        #expect(PumpSession.status(0, cargo: []) == nil)
        #expect(PumpSession.status(0, accepted: false, cargo: [0]) == nil)
        #expect(PumpSession.status(0, cargo: [0]) == 0)
    }

    /// A dose being prepared holds Auto-Off back as a bolus does, before the clock read a write starts with: it isn't
    /// only withdrawn at its turn.
    @Test func aDosePreparedAfterTheLevelKeepsAutoOffBack() async {
        let rig = await heldRig()
        await rig.settle()
        let session = rig.session
        rig.pump.nextAnswers[MessageKey(SetLowInsulinAlertRequest.self)] = [.late(seconds: 3)]
        guard let change = PumpAlarmsChange(lowInsulinUnits: 30, autoOffEnabled: true, autoOffHours: 8) else { return }
        let save = Task { await session.savePumpAlarms(change) }
        #expect(await rig.until { !rig.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty })
        await session.setPreparingDose(1)
        let clocks = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        await rig.run(for: 5)
        #expect(await rig.value(of: save) == PumpAlarmsSave(lowInsulin: .accepted, autoOff: .notSent))
        #expect(rig.pump.arrivals(of: TimeSinceResetRequest.self).count == clocks)
        await session.setPreparingDose(0)
        await rig.run(for: 10)
        #expect(rig.pump.arrivals(of: SetAutoOffAlertRequest.self).isEmpty)
    }
}
