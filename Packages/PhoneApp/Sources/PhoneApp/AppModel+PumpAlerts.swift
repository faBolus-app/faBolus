import Foundation
import faBolusCore

/// How saving a pump alert or reminder went, in faBolus's words.
public struct PumpAlertsResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
    /// Something went to the pump, whatever it answered: the screen goes back to what the pump reports. Nothing sent
    /// leaves the user's choices, to save once what held them back is over.
    public let sent: Bool

    public init(succeeded: Bool, message: String, sent: Bool = true) {
        self.succeeded = succeeded
        self.message = message
        self.sent = sent
    }
}

// MARK: - The pump's alerts and reminders

extension AppModel {
    /// The pump's alerts and reminders are set from the phone: a pump managed that way. Never a t:slim, whose
    /// alerts and reminders are on its own screen.
    public var offersPumpAlerts: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.pumpAlerts)
    }

    /// They may be changed now: only while connected.
    public var canEditPumpAlerts: Bool { offersPumpAlerts && pump.link == .connected }

    /// The pump's reminders, as it last reported them.
    public var pumpReminders: PumpReminders? { pump.reminders?.value }

    /// The pump's low insulin alert and Auto-Off, only as read at or after `since`. A screen edits only what the
    /// pump reported after it opened or after its last save, never a reading kept from before: a save writes
    /// Auto-Off every time, so an old reading (one from before a lost reply or a drop) would rewrite Auto-Off
    /// from it with no one asked.
    public func pumpAlertSettings(readSince since: Date) -> PumpUserSettings? {
        guard let read = pump.pumpSettings, read.receivedAt >= since else { return nil }
        return read.value
    }

    /// The pump's reminders, only as read at or after `since`: each save's mask is worked out from them.
    public func pumpReminders(readSince since: Date) -> PumpReminders? {
        guard let read = pump.reminders, read.receivedAt >= since else { return nil }
        return read.value
    }

    /// Reads the pump's alert settings and reminders again, when their screens open.
    public func refreshPumpAlerts() async {
        guard offersPumpAlerts else { return }
        await session.readPumpAlerts()
    }

    private var mayEditPumpAlerts: Bool {
        AccessPolicy.evaluate(.editPumpAlerts, surface: .phoneUI, context: access).allowed
    }

    /// Saves the low-insulin alert and Auto-Off together. Nothing is sent unless the pump's settings were read at or
    /// after `readSince`.
    public func savePumpAlarms(lowInsulinUnits: Int, autoOffEnabled: Bool, autoOffHours: Int, readSince: Date) async
        -> PumpAlertsResult
    {
        guard mayEditPumpAlerts else { return Self.alertsNotSent(PumpAlertsCopy.notSent) }
        guard pumpAlertSettings(readSince: readSince) != nil else {
            return Self.alertsNotSent(PumpAlertsCopy.notSentNotRead)
        }
        guard
            let change = PumpAlarmsChange(
                lowInsulinUnits: lowInsulinUnits, autoOffEnabled: autoOffEnabled, autoOffHours: autoOffHours)
        else { return Self.alertsNotSent(PumpAlertsCopy.notSentOutOfRange) }
        let save = await session.savePumpAlarms(change)
        switch (save.lowInsulin, save.autoOff) {
        case (.accepted, .accepted): return PumpAlertsResult(succeeded: true, message: PumpAlertsCopy.alarmsSaved)
        case (.unconfirmed, _), (.accepted, .unconfirmed):
            return PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.unconfirmed)
        case (.accepted, .notSent): return PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.autoOffNotSent)
        case (.accepted, .refused): return PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.autoOffNotSaved)
        case (.notSent, _): return Self.alertsNotSent(PumpAlertsCopy.notSentHeld)
        case (.refused, _): return PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.alarmsNotSaved)
        }
    }

    /// Saves a glucose reminder. Nothing is sent unless the reminders were read at or after `readSince`, nor when
    /// nothing changed from that read.
    public func saveGlucoseReminder(
        _ kind: PumpGlucoseReminderKind, enabled: Bool, thresholdMgdl: Int?, minutes: Int, readSince: Date
    ) async -> PumpAlertsResult {
        guard mayEditPumpAlerts else { return Self.alertsNotSent(PumpAlertsCopy.notSent) }
        // Checked with nothing to compare against first: that is nil only for a value the pump doesn't take.
        guard
            PumpGlucoseReminderChange(
                kind: kind, enabled: enabled, thresholdMgdl: thresholdMgdl, minutes: minutes, current: nil) != nil
        else { return Self.alertsNotSent(PumpAlertsCopy.notSentOutOfRange) }
        guard let current = pumpReminders(readSince: readSince) else {
            return Self.alertsNotSent(PumpAlertsCopy.notSentNotRead)
        }
        guard
            let change = PumpGlucoseReminderChange(
                kind: kind, enabled: enabled, thresholdMgdl: thresholdMgdl, minutes: minutes, current: current)
        else { return Self.alertsNotSent(PumpAlertsCopy.notSentUnchanged) }
        return Self.reminderResult(await session.saveGlucoseReminder(change))
    }

    /// Saves one of the pump's four meal-bolus reminders, on a read of the reminders at or after `readSince`.
    public func saveMealReminder(
        index: Int, enabled: Bool, startMinute: Int, minutes: Int, days: Int, readSince: Date
    ) async -> PumpAlertsResult {
        guard mayEditPumpAlerts else { return Self.alertsNotSent(PumpAlertsCopy.notSent) }
        if enabled, days == 0 { return Self.alertsNotSent(PumpAlertsCopy.mealNeedsDay) }
        guard
            PumpMealReminderChange(
                index: index, enabled: enabled, startMinute: startMinute, minutes: minutes, days: days, current: nil)
                != nil
        else { return Self.alertsNotSent(PumpAlertsCopy.notSentOutOfRange) }
        guard let current = pumpReminders(readSince: readSince) else {
            return Self.alertsNotSent(PumpAlertsCopy.notSentNotRead)
        }
        guard
            let change = PumpMealReminderChange(
                index: index, enabled: enabled, startMinute: startMinute, minutes: minutes, days: days,
                current: current)
        else { return Self.alertsNotSent(PumpAlertsCopy.notSentUnchanged) }
        return Self.reminderResult(await session.saveMealReminder(change))
    }

    /// Saves the site change reminder, from its screen or from a cartridge load, on a read of the reminders at or
    /// after `readSince`: its screen starts from what that read holds.
    public func saveSiteReminder(enabled: Bool, days: Int, minuteOfDay: Int, readSince: Date) async
        -> PumpAlertsResult
    {
        guard mayEditPumpAlerts else { return Self.alertsNotSent(PumpAlertsCopy.notSent) }
        guard let change = PumpSiteReminderChange(enabled: enabled, days: days, minuteOfDay: minuteOfDay) else {
            return Self.alertsNotSent(PumpAlertsCopy.notSentOutOfRange)
        }
        guard pumpReminders(readSince: readSince) != nil else {
            return Self.alertsNotSent(PumpAlertsCopy.notSentNotRead)
        }
        return Self.reminderResult(await session.saveSiteReminder(change))
    }

    /// The time the site change reminder's screen starts at: the pump's, when it holds one, else the pump's clock
    /// (the phone's until it is read) rounded up to the half hour.
    public var siteReminderStartMinute: Int {
        // A reminder never set reads 0, which is also midnight: only one that is on, or set to another time, is
        // taken as the pump's.
        if let site = pumpReminders?.siteChange, (0..<1440).contains(site.frequency),
            site.enabled || site.frequency != 0
        {
            return site.frequency
        }
        let pumpMinute = pumpDisplay(now: now).pumpMinuteOfDay ?? phoneMinuteOfDayForAlerts
        return PumpSiteReminderChange.startingMinute(pumpMinute: pumpMinute)
    }

    private var phoneMinuteOfDayForAlerts: Int {
        let parts = Calendar.current.dateComponents(in: environment.sessionConfiguration.timeZone(), from: now)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    private static func reminderResult(_ outcome: PumpWriteOutcome) -> PumpAlertsResult {
        switch outcome {
        case .accepted: return PumpAlertsResult(succeeded: true, message: PumpAlertsCopy.reminderSaved)
        case .unconfirmed: return PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.unconfirmed)
        case .refused: return PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.reminderNotSaved)
        case .notSent: return alertsNotSent(PumpAlertsCopy.notSentHeld)
        }
    }

    private static func alertsNotSent(_ why: String) -> PumpAlertsResult {
        PumpAlertsResult(succeeded: false, message: why, sent: false)
    }
}
