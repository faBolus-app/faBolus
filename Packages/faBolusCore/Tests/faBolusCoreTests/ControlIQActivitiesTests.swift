import Foundation
import Testing
@testable import faBolusCore

/// The rules for Exercise, Sleep and the sleep schedules: when Tandem's Mobi app opens them, what a schedule save
/// refuses, which fields it marks changed, and the words, which follow the pump's next read.
@Suite struct ControlIQActivitiesTests {
    private let on = ControlIQStatus(isEnabled: true, activity: .normal)

    private func schedule(_ enabled: Bool, _ days: Int, _ start: Int, _ end: Int) -> ControlIQSleepSchedule {
        ControlIQSleepSchedule(enabled: enabled, days: days, startMinutes: start, endMinutes: end)
    }

    @Test func theSwitchesNeedControlIQACGMSessionAndNoMalfunction() {
        #expect(ControlIQActivities.closed(controlIQ: on, cgmSessionActive: true, malfunction: false) == nil)
        let off = ControlIQStatus(isEnabled: false, activity: .normal)
        #expect(ControlIQActivities.closed(controlIQ: off, cgmSessionActive: true, malfunction: false) == .controlIQOff)
        #expect(ControlIQActivities.closed(controlIQ: on, cgmSessionActive: false, malfunction: false) == .noCGMSession)
        #expect(ControlIQActivities.closed(controlIQ: on, cgmSessionActive: true, malfunction: true) == .malfunction)
        #expect(ControlIQActivities.closed(controlIQ: nil, cgmSessionActive: true, malfunction: false) == .notRead)
        #expect(ControlIQActivities.closed(controlIQ: on, cgmSessionActive: nil, malfunction: false) == .notRead)
    }

    @Test func theSchedulesNeedControlIQButNoCGMSession() {
        #expect(ControlIQActivities.schedulesClosed(controlIQ: on, malfunction: false) == nil)
        let off = ControlIQStatus(isEnabled: false, activity: .sleep)
        #expect(ControlIQActivities.schedulesClosed(controlIQ: off, malfunction: false) == .controlIQOff)
        #expect(ControlIQActivities.schedulesClosed(controlIQ: on, malfunction: true) == .malfunction)
        #expect(ControlIQActivities.schedulesClosed(controlIQ: nil, malfunction: false) == .notRead)
    }

    /// The same start and end is refused even for a slot being turned off, as Tandem's app refuses it.
    @Test func theSameStartAndEndIsRefusedEvenOff() {
        #expect(SleepSchedules.problem(schedule(true, 0x7F, 600, 600), other: nil) == .sameTime)
        #expect(SleepSchedules.problem(schedule(false, 0x7F, 600, 600), other: nil) == .sameTime)
        #expect(SleepSchedules.problem(schedule(false, 0, 600, 700), other: nil) == nil)
        #expect(SleepSchedules.problem(schedule(true, 0, 600, 700), other: nil) == .noDays)
        #expect(SleepSchedules.problem(schedule(true, 0x7F, 0, 1440), other: nil) == .outOfRange)
        #expect(SleepSchedules.problem(schedule(true, 0x80, 0, 60), other: nil) == .outOfRange)
    }

    @Test func overlapsFollowTandemsRule() {
        let nights = schedule(true, 0x7F, 22 * 60, 7 * 60)
        // Wednesday morning falls in Tuesday's night.
        #expect(SleepSchedules.problem(schedule(true, 0x04, 6 * 60, 8 * 60), other: nights) == .overlap)
        // An afternoon nap doesn't.
        #expect(SleepSchedules.problem(schedule(true, 0x7F, 13 * 60, 15 * 60), other: nights) == nil)
        // The other slot off doesn't count.
        let offNights = schedule(false, 0x7F, 22 * 60, 7 * 60)
        #expect(SleepSchedules.problem(schedule(true, 0x04, 6 * 60, 8 * 60), other: offNights) == nil)
        // A slot being turned off overlaps nothing.
        #expect(SleepSchedules.problem(schedule(false, 0x04, 6 * 60, 8 * 60), other: nights) == nil)
    }

    /// Tandem's app doesn't carry a Sunday night into Monday; faBolus does.
    @Test func sundayNightMeetsMondayMorning() {
        let sunday = schedule(true, 0x40, 22 * 60, 7 * 60)
        let monday = schedule(true, 0x01, 5 * 60, 6 * 60)
        #expect(SleepSchedules.overlaps(sunday, monday))
        #expect(SleepSchedules.overlaps(monday, sunday))
        #expect(!SleepSchedules.overlaps(schedule(true, 0x40, 20 * 60, 23 * 60), monday))
    }

    /// Whether a schedule runs at a minute of the week: from its start up to its end, past midnight into the next
    /// day, Sunday's night into Monday, and never while off.
    @Test func aScheduleRunsFromItsStartUpToItsEnd() {
        let monday = schedule(true, 0x01, 22 * 60, 7 * 60)
        #expect(SleepSchedules.runs([monday], atMinuteOfWeek: 23 * 60))
        #expect(SleepSchedules.runs([monday], atMinuteOfWeek: 1440 + 6 * 60))
        #expect(!SleepSchedules.runs([monday], atMinuteOfWeek: 1440 + 7 * 60))
        #expect(!SleepSchedules.runs([monday], atMinuteOfWeek: 21 * 60))
        let sunday = schedule(true, 0x40, 22 * 60, 7 * 60)
        #expect(SleepSchedules.runs([sunday], atMinuteOfWeek: 3 * 60))
        #expect(!SleepSchedules.runs([schedule(false, 0x7F, 22 * 60, 7 * 60)], atMinuteOfWeek: 23 * 60))
    }

    @Test func changesAreTheFieldsThatDiffer() {
        let read = schedule(true, 0x7F, 1320, 420)
        #expect(SleepSchedules.changes(from: read, to: read).isEmpty)
        #expect(SleepSchedules.changes(from: read, to: schedule(false, 0x7F, 1320, 420)) == .enabled)
        #expect(SleepSchedules.changes(from: read, to: schedule(true, 0x1F, 1300, 420)) == [.days, .start])
        #expect(!SleepSchedules.canSave(read, read: read))
        #expect(SleepSchedules.canSave(schedule(false, 0, 1320, 420), read: read))
        #expect(!SleepSchedules.canSave(schedule(true, 0, 1320, 420), read: read))
    }

    /// A slot the pump has never set (midnight to midnight) takes no times faBolus makes up: its times may be
    /// saved only once the user has picked both. A slot the pump has set keeps its own times without a pick.
    @Test func aNeverSetSlotWaitsForBothTimesToBePicked() {
        let neverSet = schedule(false, 0, 0, 0)
        #expect(SleepSchedules.neverSet(neverSet))
        #expect(!SleepSchedules.timesChosen(read: neverSet, picked: []))
        #expect(!SleepSchedules.timesChosen(read: neverSet, picked: .start))
        #expect(!SleepSchedules.timesChosen(read: neverSet, picked: .end))
        #expect(SleepSchedules.timesChosen(read: neverSet, picked: [.start, .end]))
        let set = schedule(false, 0x7F, 1320, 420)
        #expect(!SleepSchedules.neverSet(set))
        #expect(SleepSchedules.timesChosen(read: set, picked: []))
    }

    /// The words say what the pump's next read shows, not what was asked.
    @Test func theWordsFollowTheRead() {
        func said(
            _ a: ControlIQSwitch, _ on: Bool, _ outcome: PumpWriteOutcome, _ after: ControlIQActivity?,
            before: ControlIQActivity? = .normal
        ) -> String {
            let status = after.map { ControlIQStatus(isEnabled: true, activity: $0) }
            return ControlIQActivityCopy.result(
                a, on: on, change: ControlIQActivityChange(outcome: outcome, after: status), before: before)
        }
        #expect(said(.sleep, true, .accepted, .sleep) == "Sleep started.")
        #expect(said(.sleep, true, .accepted, .sleep, before: .exercise) == "Sleep started; Exercise is off now.")
        #expect(said(.exercise, false, .accepted, .normal) == "Exercise stopped.")
        #expect(said(.sleep, true, .accepted, .normal).hasSuffix(ControlIQActivityCopy.nowOn(.normal)))
        #expect(said(.sleep, true, .unconfirmed, .sleep).hasSuffix(ControlIQActivityCopy.nowOn(.sleep)))
        #expect(said(.exercise, true, .refused, nil) == "Exercise didn't start.")
    }

    @Test func scheduleWordsFollowTheRead() {
        let asked = schedule(true, 0x7F, 1320, 420)
        #expect(
            SleepScheduleCopy.result(slot: 0, asked: asked, save: .init(outcome: .accepted, after: asked))
                == "Schedule 1 saved.")
        // A slot turned off is off whatever times the pump keeps.
        #expect(
            SleepScheduleCopy.result(
                slot: 1, asked: schedule(false, 0x7F, 1320, 420),
                save: .init(outcome: .accepted, after: schedule(false, 0, 0, 0))) == "Schedule 2 saved.")
        let other = SleepScheduleCopy.result(
            slot: 0, asked: asked, save: .init(outcome: .accepted, after: schedule(true, 0x1F, 1320, 420)))
        #expect(other != "Schedule 1 saved.")
        let refused = SleepScheduleCopy.result(slot: 0, asked: asked, save: .init(outcome: .refused))
        #expect(refused == "Schedule 1 wasn't saved.")
    }

    @Test func daysRunMondayFirst() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        #expect(SleepScheduleCopy.days(0x7F, calendar: calendar) == SleepScheduleCopy.everyDay)
        #expect(SleepScheduleCopy.days(0x41, calendar: calendar) == "Mon, Sun")
        let off = SleepScheduleCopy.summary(schedule(false, 0x7F, 1320, 420), calendar: calendar)
        #expect(off == SleepScheduleCopy.off)
    }
}
