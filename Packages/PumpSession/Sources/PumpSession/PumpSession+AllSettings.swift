import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// For a copy of the settings, on Nightscout or in a file. Reads what the pump's settings pages read when they open:
    /// its alerts, reminders, sounds, snooze, button bolus and sleep schedules, then every profile. One at a time and
    /// behind everything else, on a pump whose settings are set from the phone. It stops for a bolus, or one being prepared, at a lost link, and at the first read the
    /// pump leaves unanswered. Returns whether all of it was asked and
    /// the profiles came back whole: a read the pump doesn't have doesn't count against it.
    public func readAllSettings() async -> Bool {
        guard connectionCapabilities?.managementActions.isSuperset(of: [.pumpAlerts, .profiles]) == true else {
            return false
        }
        let reads: [any TandemMessages.Message] = [
            PumpSettingsRequest(), RemindersRequest(), CGMGlucoseAlertSettingsRequest(), CGMRateAlertSettingsRequest(),
            CGMOORAlertSettingsRequest(), PumpGlobalsRequest(), SnoozeSettingsRequest(),
            ControlIQSleepScheduleRequest(), CGMHardwareInfoRequest()
        ]
        for read in reads {
            guard state.link.isConnected, !bolusUnderway, preparingDose == 0 else { return false }
            let result = await exchange(
                read, priority: isSuspected(read) ? .probe : .settings, deadline: config.backgroundReadDeadline)
            if case .unknown = result { return false }
        }
        return await readProfiles(at: .settings)
    }
}
