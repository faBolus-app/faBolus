import Foundation
import faBolusCore

extension AppModel {
    /// When the user usually sleeps, in minutes after midnight: today's Control-IQ Sleep schedule on the pump, or the bedtime
    /// check's own times, whether or not that check is on. Only for what may be done less often then.
    public var usualNight: (start: Int, end: Int) {
        let calendar = BedtimeWording().calendar
        let schedule = pump.sleepSchedules?.value.first {
            $0.starts(on: now, calendar: calendar) && $0.startMinutes != $0.endMinutes
        }
        if let schedule { return (schedule.startMinutes % 1440, schedule.endMinutes % 1440) }
        return (settings.bedtimeCheck.bedtimeMinutes, settings.bedtimeCheck.wakeMinutes)
    }

    /// Glucose of the last `hours`, oldest first, as the chart shows it.
    public func recentGlucose(hours: Double) -> [GlucoseReading] {
        glucoseHistory.filter { $0.date <= now && $0.date >= now.addingTimeInterval(-hours * 3600) }
    }
}
