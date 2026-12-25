import Foundation

/// The wake time quiet mode offers as its end: when the night's Control-IQ Sleep schedule on the pump ends, or, with none
/// to follow, the bedtime check's own wake time.
public struct QuietWakeTime: Sendable, Hashable {
    public var date: Date
    /// It is the end of a Sleep schedule on the pump.
    public var fromSleepSchedule: Bool

    public init(date: Date, fromSleepSchedule: Bool) {
        self.date = date
        self.fromSleepSchedule = fromSleepSchedule
    }

    /// - Parameter settings: the bedtime check's, which say whether the wake time follows the pump, and hold the user's own.
    public init(
        sleepSchedules: [ControlIQSleepSchedule]?, settings: BedtimeCheckSettings, now: Date, calendar: Calendar
    ) {
        // The night under way started yesterday; once its schedule has ended, the next is tonight's.
        for evening in [now.addingTimeInterval(-86400), now] where settings.wakeFollowsSleepSchedule {
            for schedule in sleepSchedules ?? []
            where schedule.starts(on: evening, calendar: calendar) && schedule.endMinutes != schedule.startMinutes {
                let start = calendar.date(
                    bySettingHour: schedule.startMinutes / 60 % 24, minute: schedule.startMinutes % 60, second: 0,
                    of: evening)
                guard let start else { continue }
                let end = BedtimePlanner.next(schedule.endMinutes % 1440, after: start, calendar: calendar)
                if end > now {
                    self.init(date: end, fromSleepSchedule: true)
                    return
                }
            }
        }
        self.init(
            date: BedtimePlanner.next(settings.wakeMinutes, after: now, calendar: calendar), fromSleepSchedule: false)
    }
}
