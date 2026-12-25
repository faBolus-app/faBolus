import Foundation
import Testing

@testable import faBolusCore

/// The end quiet mode suggests: when the night's Sleep schedule on the pump ends, else the bedtime check's wake time.
@Suite struct QuietWakeTimeTests {
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    /// 2026-12-23 is a Wednesday.
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// Weeknights 22:30 to 06:45; Monday is bit 0.
    let weeknights = ControlIQSleepSchedule(enabled: true, days: 0b0001_1111, startMinutes: 1350, endMinutes: 405)

    func wake(_ now: Date, _ schedules: [ControlIQSleepSchedule]?, _ settings: BedtimeCheckSettings = .init())
        -> QuietWakeTime
    { QuietWakeTime(sleepSchedules: schedules, settings: settings, now: now, calendar: calendar) }

    @Test func itIsTheEndOfTheNightsSleepSchedule() {
        #expect(wake(at(23, 21), [weeknights]) == QuietWakeTime(date: at(24, 6, 45), fromSleepSchedule: true))
        // In the night, the same morning.
        #expect(wake(at(24, 2), [weeknights]) == QuietWakeTime(date: at(24, 6, 45), fromSleepSchedule: true))
        // In the morning, once it has ended, tonight's.
        #expect(wake(at(24, 9), [weeknights]) == QuietWakeTime(date: at(25, 6, 45), fromSleepSchedule: true))
    }

    @Test func aScheduleThatStartsAfterMidnightEndsTheSameDay() {
        let late = ControlIQSleepSchedule(enabled: true, days: 0b0111_1111, startMinutes: 30, endMinutes: 480)
        #expect(wake(at(24, 1), [late]) == QuietWakeTime(date: at(24, 8), fromSleepSchedule: true))
    }

    @Test func withoutOneTonightItIsTheBedtimeChecksWakeTime() {
        let seven = BedtimeCheckSettings(wakeMinutes: 7 * 60)
        // Saturday night has none.
        #expect(wake(at(26, 21), [weeknights], seven) == QuietWakeTime(date: at(27, 7), fromSleepSchedule: false))
        #expect(wake(at(23, 21), nil, seven) == QuietWakeTime(date: at(24, 7), fromSleepSchedule: false))
        var off = weeknights
        off.enabled = false
        #expect(!wake(at(23, 21), [off], seven).fromSleepSchedule)
        // The user has said not to follow the pump.
        let own = BedtimeCheckSettings(wakeMinutes: 9 * 60, wakeFollowsSleepSchedule: false)
        #expect(wake(at(23, 21), [weeknights], own) == QuietWakeTime(date: at(24, 9), fromSleepSchedule: false))
    }
}
