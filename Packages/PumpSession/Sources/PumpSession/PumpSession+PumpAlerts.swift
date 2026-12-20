import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// Only to a pump whose capabilities offer it; a t:slim gets nothing. Not while a bolus is being prepared or
    /// goes: none of these writes is on record from a real Mobi, so each waits while a bolus is followed, and a
    /// save would sit unanswered until it ends. Auto-Off can stop insulin, so it is held as a delivery write is.
    private var managesPumpAlerts: Bool {
        connectionCapabilities?.managementActions.contains(.pumpAlerts) == true && state.link.isConnected
            && !bolusUnderway && preparingDose == 0
    }

    private func pumpAlertsMayGo() -> Bool { managesPumpAlerts }

    /// Reads the pump's alert settings and reminders, as Tandem's Mobi app does when its screens open.
    public func readPumpAlerts() {
        guard connectionCapabilities?.managementActions.contains(.pumpAlerts) == true, state.link.isConnected
        else { return }
        readAfterAlertWrite([PumpSettingsRequest(), RemindersRequest()])
    }

    /// Saves the low-insulin alert and Auto-Off as Tandem's Mobi app's Save does: the low-insulin level
    /// (SetLowInsulinAlert), always sent, then, only once the pump takes it, Auto-Off (SetAutoOffAlert, in hours,
    /// both fields marked changed). The pump's settings are read again either way, so the screen shows what the
    /// pump holds. One save of the pair at a time; a second is not sent.
    public func savePumpAlarms(_ change: PumpAlarmsChange) async -> PumpAlarmsSave {
        // Both are built before either goes, so a value TandemKit won't encode sends neither.
        guard managesPumpAlerts,
            let lowRequest = built(
                SetLowInsulinAlertRequest(insulinThreshold: change.lowInsulinUnits), "SetLowInsulinAlertRequest"),
            let autoOffRequest = built(
                SetAutoOffAlertRequest(
                    enableAutoOff: change.autoOffEnabled, autoOffDuration: change.autoOffHours,
                    bitmask: change.autoOffChanges),
                "SetAutoOffAlertRequest")
        else { return .notSent }
        guard writesUnderWay.insert(.pumpAlarms).inserted else { return .notSent }
        defer { writesUnderWay.remove(.pumpAlarms) }
        let lowInsulin = await signedWrite(lowRequest) { message in
            guard let reply = message as? SetLowInsulinAlertResponse else { return nil }
            return Self.status(reply.status, accepted: reply.accepted, cargo: reply.cargo)
        }
        var autoOff = PumpWriteOutcome.notSent
        // Asked again before Auto-Off goes, and once more when its turn comes: a bolus may have started, or begun
        // being prepared, while the level was out.
        if lowInsulin == .accepted, managesPumpAlerts {
            autoOff = await signedWrite(
                autoOffRequest,
                status: { message in
                    guard let reply = message as? SetAutoOffAlertResponse else { return nil }
                    return Self.status(reply.status, accepted: reply.accepted, cargo: reply.cargo)
                },
                stillWanted: { await self.pumpAlertsMayGo() })
        }
        guard lowInsulin != .notSent else { return PumpAlarmsSave(lowInsulin: .notSent, autoOff: .notSent) }
        readAfterAlertWrite([PumpSettingsRequest()])
        return PumpAlarmsSave(lowInsulin: lowInsulin, autoOff: autoOff)
    }

    /// Saves a glucose reminder (SetBGReminder), then reads the reminders again. Tandem's Mobi app reads them
    /// again only after the after-bolus one; faBolus reads after each, so the screen shows what the pump holds.
    public func saveGlucoseReminder(_ change: PumpGlucoseReminderChange) async -> PumpWriteOutcome {
        guard managesPumpAlerts,
            let request = built(
                SetBgReminderRequest(
                    reminderType: change.kind.rawValue, enabledBGReminder: change.enabled,
                    reminderThreshold: change.thresholdMgdl, reminderMinutes: UInt32(change.minutes),
                    bitmask: change.changes),
                "SetBgReminderRequest")
        else { return .notSent }
        let outcome = await oneAtATime(.pumpReminders) {
            await signedWrite(request) { message in
                guard let reply = message as? SetBgReminderResponse else { return nil }
                return Self.status(reply.status, cargo: reply.cargo)
            }
        }
        readAfterAlertWrite([RemindersRequest()])
        return outcome
    }

    /// Saves one of the pump's four meal-bolus reminders (SetMissedMealBolusReminder), then reads the reminders
    /// again.
    public func saveMealReminder(_ change: PumpMealReminderChange) async -> PumpWriteOutcome {
        guard managesPumpAlerts,
            let request = built(
                SetMissedMealBolusReminderRequest(
                    reminderIndex: change.index, enabledReminder: change.enabled, startTime: change.startMinute,
                    endTime: change.endMinute, selectedDays: change.days, bitmask: change.changes),
                "SetMissedMealBolusReminderRequest")
        else { return .notSent }
        let outcome = await oneAtATime(.pumpReminders) {
            await signedWrite(request) { message in
                guard let reply = message as? SetMissedMealBolusReminderResponse else { return nil }
                return Self.status(reply.status, cargo: reply.cargo)
            }
        }
        readAfterAlertWrite([RemindersRequest()])
        return outcome
    }

    /// Saves the site change reminder (SetSiteChangeReminder), then reads the reminders and the pump's clock
    /// again, as Tandem's Mobi app does.
    public func saveSiteReminder(_ change: PumpSiteReminderChange) async -> PumpWriteOutcome {
        guard managesPumpAlerts,
            let request = built(
                SetSiteChangeReminderRequest(
                    enable: change.enabled, dayCount: change.days, timeOfDayMinutes: UInt32(change.minuteOfDay),
                    bitmask: change.changes),
                "SetSiteChangeReminderRequest")
        else { return .notSent }
        let outcome = await oneAtATime(.pumpReminders) {
            await signedWrite(request) { message in
                guard let reply = message as? SetSiteChangeReminderResponse else { return nil }
                return Self.status(reply.status, cargo: reply.cargo)
            }
        }
        readAfterAlertWrite([RemindersRequest(), TimeSinceResetRequest()])
        return outcome
    }

    /// A reply's status, failing closed: one with no cargo, or whose `accepted` says no, counts as refused.
    /// TandemKit reads an empty or short reply to the alert, reminder and CGM alert writes as refused too; this
    /// keeps it so whatever it reads.
    static func status(_ status: Int, accepted: Bool = true, cargo: [UInt8]) -> Int? {
        cargo.isEmpty || !accepted ? nil : status
    }

    private func readAfterAlertWrite(_ reads: [any TandemMessages.Message]) {
        for read in reads where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) }) {
            enqueue([read], priority: .settings)
        }
    }
}
