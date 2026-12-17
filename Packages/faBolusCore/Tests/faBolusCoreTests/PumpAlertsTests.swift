import Foundation
import Testing
@testable import faBolusCore

/// The pump alert and reminder screens' rules: the ranges Tandem's Mobi app offers, and the masks it marks for
/// what changed.
@Suite struct PumpAlertsTests {
    private static let off = reminder(enabled: false)

    private static func reminder(
        enabled: Bool, frequency: Int = 0, start: Int = 0, end: Int = 0, days: Int = 0
    ) -> PumpReminders.Reminder {
        PumpReminders.Reminder(enabled: enabled, frequency: frequency, startMinute: start, endMinute: end, days: days)
    }

    private func glucose(
        _ kind: PumpGlucoseReminderKind, _ enabled: Bool, _ mgdl: Int?, _ minutes: Int, _ current: PumpReminders?
    ) -> PumpGlucoseReminderChange? {
        PumpGlucoseReminderChange(kind: kind, enabled: enabled, thresholdMgdl: mgdl, minutes: minutes, current: current)
    }

    private func meal(
        _ index: Int = 0, enabled: Bool = true, start: Int, minutes: Int, days: Int, _ current: PumpReminders? = nil
    ) -> PumpMealReminderChange? {
        PumpMealReminderChange(
            index: index, enabled: enabled, startMinute: start, minutes: minutes, days: days, current: current)
    }

    private func reminders(
        low: PumpReminders.Reminder = PumpAlertsTests.off, afterBolus: PumpReminders.Reminder = PumpAlertsTests.off,
        meal: PumpReminders.Reminder = PumpAlertsTests.off, lowMgdl: Int = 80
    ) -> PumpReminders {
        PumpReminders(
            lowGlucose: low, highGlucose: Self.off, siteChange: Self.off,
            mealBolus: [meal, Self.off, Self.off, Self.off], afterBolus: afterBolus, lowGlucoseMgdl: lowMgdl,
            highGlucoseMgdl: 200, siteChangeDays: 3)
    }

    @Test func theLowInsulinLevelAndAutoOffStayInTandemsRanges() {
        #expect(PumpAlarmsChange(lowInsulinUnits: 15, autoOffEnabled: true, autoOffHours: 5) != nil)
        #expect(PumpAlarmsChange(lowInsulinUnits: 40, autoOffEnabled: false, autoOffHours: 24) != nil)
        #expect(PumpAlarmsChange(lowInsulinUnits: 14, autoOffEnabled: false, autoOffHours: 12) == nil)
        #expect(PumpAlarmsChange(lowInsulinUnits: 41, autoOffEnabled: false, autoOffHours: 12) == nil)
        #expect(PumpAlarmsChange(lowInsulinUnits: 20, autoOffEnabled: true, autoOffHours: 4) == nil)
        #expect(PumpAlarmsChange(lowInsulinUnits: 20, autoOffEnabled: true, autoOffHours: 25) == nil)
        // Both of Auto-Off's fields are always marked changed, as Tandem's Mobi app sends them.
        #expect(PumpAlarmsChange(lowInsulinUnits: 20, autoOffEnabled: true, autoOffHours: 12)?.autoOffChanges == 3)
    }

    @Test func eachGlucoseReminderHasItsOwnRanges() {
        #expect(PumpGlucoseReminderKind.low.thresholdRange == 70...120)
        #expect(PumpGlucoseReminderKind.high.thresholdRange == 150...300)
        #expect(PumpGlucoseReminderKind.afterBolus.thresholdRange == nil)
        #expect(PumpGlucoseReminderKind.low.minutesRange == 10...20)
        #expect(PumpGlucoseReminderKind.high.minutesRange == 60...180)
        #expect(PumpGlucoseReminderKind.afterBolus.minutesRange == 60...180)
        // The type byte Tandem's Mobi app sends.
        #expect(PumpGlucoseReminderKind.allCases.map(\.rawValue) == [0, 1, 2])
    }

    /// The low and high reminders mark only what differs from the pump's last report; with none read, all three.
    @Test func aGlucoseReminderMarksWhatChanged() {
        let read = reminders(low: Self.reminder(enabled: true, frequency: 15), lowMgdl: 80)
        #expect(glucose(.low, true, 90, 15, read)?.changes == 0x02)
        #expect(glucose(.low, false, 80, 12, read)?.changes == 0x05)
        #expect(glucose(.low, true, 80, 15, read) == nil, "nothing changed")
        #expect(glucose(.high, true, 250, 90, nil)?.changes == 0x07)
        #expect(glucose(.low, true, 69, 15, nil) == nil)
        #expect(glucose(.high, true, 250, 59, nil) == nil)
        #expect(glucose(.high, true, nil, 90, nil) == nil, "the high reminder needs its level")
    }

    /// The after-bolus reminder has no level: 0 is sent, and on or off and the minutes are always marked.
    @Test func theAfterBolusReminderSendsNoLevel() {
        let change = glucose(.afterBolus, true, nil, 90, reminders())
        #expect(change?.thresholdMgdl == 0 && change?.changes == 0x05)
        let held = reminders(afterBolus: Self.reminder(enabled: true, frequency: 90))
        #expect(glucose(.afterBolus, true, nil, 90, held) == nil)
    }

    /// A meal-bolus window's end is its start plus its length, past midnight into the next day, and a change to the
    /// start or the length marks both the start and the end, as Tandem's Mobi app marks them.
    @Test func aMealReminderWindowWrapsMidnight() {
        let late = meal(3, start: 23 * 60, minutes: 120, days: 0x7F)
        #expect(late?.endMinute == 60 && late?.changes == 0x0F)
        let read = reminders(meal: Self.reminder(enabled: true, start: 720, end: 840, days: 0x1F))
        #expect(read.mealBolus[0].mealWindow?.startMinute == 720 && read.mealBolus[0].mealWindow?.minutes == 120)
        #expect(meal(start: 720, minutes: 150, days: 0x1F, read)?.changes == 0x06)
        #expect(meal(start: 720, minutes: 120, days: 0x7F, read)?.changes == 0x08)
        #expect(meal(enabled: false, start: 720, minutes: 120, days: 0x1F, read)?.changes == 0x01)
        #expect(meal(start: 720, minutes: 120, days: 0x1F, read) == nil, "nothing changed")
    }

    @Test func aMealReminderStaysInTandemsRangesAndRunsOnSomeDay() {
        #expect(meal(4, start: 0, minutes: 60, days: 1) == nil)
        #expect(meal(start: 0, minutes: 4, days: 1) == nil)
        #expect(meal(start: 0, minutes: 241, days: 1) == nil)
        #expect(meal(start: 1440, minutes: 60, days: 1) == nil)
        #expect(meal(start: 0, minutes: 60, days: 0) == nil, "on for no day")
        #expect(meal(enabled: false, start: 0, minutes: 60, days: 0) != nil)
    }

    /// A reminder never set (both times 0) has no window: the screen offers 12:00 for 2 hours.
    @Test func anUnsetMealReminderHasNoWindow() {
        #expect(Self.off.mealWindow == nil)
        #expect(Self.reminder(enabled: false, start: 0xFFFF, end: 60).mealWindow == nil)
    }

    @Test func theSiteReminderTakesOneToThreeDays() {
        #expect(PumpSiteReminderChange(enabled: true, days: 1, minuteOfDay: 0)?.changes == 0x07)
        #expect(PumpSiteReminderChange(enabled: true, days: 3, minuteOfDay: 1439) != nil)
        #expect(PumpSiteReminderChange(enabled: true, days: 0, minuteOfDay: 600) == nil)
        #expect(PumpSiteReminderChange(enabled: true, days: 4, minuteOfDay: 600) == nil)
        #expect(PumpSiteReminderChange(enabled: true, days: 2, minuteOfDay: 1440) == nil)
        // A time the pump doesn't hold starts at its clock rounded up to the half hour.
        #expect(PumpSiteReminderChange.startingMinute(pumpMinute: 601) == 630)
        #expect(PumpSiteReminderChange.startingMinute(pumpMinute: 630) == 630)
        #expect(PumpSiteReminderChange.startingMinute(pumpMinute: 1435) == 0)
    }

    @Test func theMealRemindersSummaries() {
        #expect(PumpAlertsCopy.mealSlot(0) == "Pump reminder 1")
        #expect(PumpAlertsCopy.daysText(0b101) == "Mon, Wed")
        #expect(
            PumpAlertsCopy.mealSummary(enabled: true, start: "8:00 AM", end: "10:00 AM", days: 0x7F)
                == "Daily, 8:00 AM–10:00 AM")
    }
}
