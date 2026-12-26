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

// MARK: - For a restore

extension PumpSession {
    /// Reads the settings of `groups` now, each once, and waits for them: what a restore compares with before each write and
    /// after it, and asked for in the user's name, unlike `readAllSettings`. Only reads, each one the pump is asked anyway,
    /// on a pump whose settings are set from the phone. Returns whether every setting of them was read since: a reply that
    /// didn't come, or came short and was left out, leaves what was read before in place, which must not be taken for what
    /// the pump has now.
    public func readForRestore(_ groups: [PumpRestore.Group]) async -> Bool {
        guard state.link.isConnected,
            groups.allSatisfy({ $0.gatedWrite.hasRequiredCapability(in: state.capabilities) })
        else { return false }
        let start = clock()
        var asked: Set<MessageKey> = []
        for read in groups.flatMap(Self.restoreReads) where asked.insert(MessageKey(read)).inserted {
            guard state.link.isConnected, !bolusUnderway, preparingDose == 0, case .reply = await readBack(read) else {
                return false
            }
        }
        let needsProfiles = groups.contains {
            switch $0 {
            // Each is judged against the profiles.
            case .limits, .profile, .activeProfile, .controlIQ, .buttonBolus: return true
            case .sleepSchedules, .lowInsulin, .glucoseAlerts, .reminders, .sounds: return false
            }
        }
        if needsProfiles, await !readProfiles() { return false }
        return groups.flatMap(restoreReceipts).allSatisfy { $0.map { $0 >= start } ?? false }
    }

    /// When each of `group`'s settings was last read.
    private func restoreReceipts(_ group: PumpRestore.Group) -> [Date?] {
        switch group {
        case .limits: return [state.maxBolusUnits?.receivedAt, state.maxBasalUnitsPerHour?.receivedAt]
        case .profile, .activeProfile: return [state.maxBasalUnitsPerHour?.receivedAt, state.controlIQ?.receivedAt]
        case .controlIQ: return [state.controlIQSettings?.receivedAt]
        case .sleepSchedules: return [state.controlIQ?.receivedAt, state.sleepSchedules?.receivedAt]
        case .lowInsulin: return [state.pumpSettings?.receivedAt]
        case .glucoseAlerts:
            return [
                state.cgmGlucoseAlerts?.receivedAt, state.cgmRateAlerts?.receivedAt,
                state.cgmOutOfRangeAlert?.receivedAt
            ]
        case .reminders: return [state.reminders?.receivedAt]
        case .sounds:
            return [state.pumpSounds?.receivedAt, state.alertSnooze?.receivedAt, state.cgmAlertSound?.receivedAt]
        case .buttonBolus: return [state.quickBolus?.receivedAt]
        }
    }

    private static func restoreReads(_ group: PumpRestore.Group) -> [any TandemMessages.Message] {
        switch group {
        case .limits: return [GlobalMaxBolusSettingsRequest(), BasalLimitSettingsRequest()]
        // A profile is held to the basal limit and to Control-IQ's rules.
        case .profile, .activeProfile: return [BasalLimitSettingsRequest(), ControlIQInfoV2Request()]
        case .controlIQ: return [ControlIQInfoV2Request()]
        case .sleepSchedules: return [ControlIQInfoV2Request(), ControlIQSleepScheduleRequest()]
        case .lowInsulin: return [PumpSettingsRequest()]
        case .glucoseAlerts:
            return [CGMGlucoseAlertSettingsRequest(), CGMRateAlertSettingsRequest(), CGMOORAlertSettingsRequest()]
        case .reminders: return [RemindersRequest()]
        case .sounds: return [PumpGlobalsRequest(), SnoozeSettingsRequest(), CGMHardwareInfoRequest()]
        case .buttonBolus: return [PumpGlobalsRequest()]
        }
    }
}
