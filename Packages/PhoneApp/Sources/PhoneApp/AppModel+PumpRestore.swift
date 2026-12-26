import Foundation
import PumpSession
import faBolusCore

/// How restoring one group of settings to the pump ended.
public enum PumpRestoreEnd: Sendable, Hashable {
    /// The pump now reports every value it could set; `leftOut` is what it couldn't, and why.
    case done(leftOut: String?)
    /// Nothing was sent, for this reason.
    case notStarted(String)
    /// The pump's settings aren't as they were shown, so nothing was sent: the user looks again.
    case changed
    /// It stopped, for this reason, after `written` writes the pump took and reported back.
    case stopped(String, written: Int)

    public var message: String {
        switch self {
        case .done(nil): return "Restored. The pump reports the backup’s values."
        case .done(let leftOut?): return "Restored what could be, and the pump reports it. " + leftOut
        case .notStarted(let why): return "Nothing was sent to the pump. " + why
        case .changed:
            return "Nothing was sent: the pump’s settings have changed since they were shown. Look at them again."
        case .stopped(let why, let written):
            let before =
                written == 0
                ? "" : " \(written == 1 ? "One change" : "\(written) changes") before it went through and stayed."
            return "Stopped. \(why)\(before) What shows is what the pump has now."
        }
    }
}

/// A backup's pump settings beside the paired pump's, as read for the user to look at.
public struct PumpComparison: Sendable {
    public let madeAt: Date
    public let restore: PumpRestore
    /// The pump compared with. Another one paired since is never written to from this.
    let peripheralID: UUID
    public let model: PumpModel
    /// The pump's settings were read now. False on a pump with its own screen, and when they couldn't be.
    public let isFresh: Bool
}

// MARK: - Restoring the pump's settings

/// Nothing here is automatic, and none of it is a new way to the pump: the user confirms each group beside what the pump
/// has, and each write goes through the same save as its settings screen, with its policy, its checks and its hold for a
/// bolus. One write at a time, and each is read back before the next.
extension AppModel {
    /// A group's restore gives up on what waits longer than this for its turn: a write goes while the user is looking.
    static let restoreStepLimit: TimeInterval = 60

    public var waitingPumpRestore: (madeAt: Date, pump: PumpSettingsBackup)? {
        backupKeeping.waiting.map { ($0.madeAt, $0.pump) }
    }

    /// Keeps a backup's pump settings on this phone until they are restored or let go of, since a new pump has to be paired
    /// first. Keeping them sends nothing.
    public func keepForPump(_ contents: BackupContents) {
        guard let pump = contents.pump else { return }
        keepBackup { $0.waiting = .init(madeAt: contents.madeAt, pump: pump) }
    }

    public func dropWaitingPumpRestore() { keepBackup { $0.waiting = nil } }

    /// The waiting settings beside what the pump has, read now where the phone may set them. Nil with nothing waiting, or no
    /// pump.
    public func comparePump() async -> PumpComparison? {
        guard let waiting = backupKeeping.waiting, let pairing else { return nil }
        let isFresh =
            await !bolusGoingOrUnsettled() && pump.link == .connected
            ? await session.readForRestore(Self.everyPumpGroup) : false
        return await comparison(waiting, pairing, isFresh: isFresh)
    }

    private func comparison(
        _ waiting: BackupKeeping.Waiting, _ pairing: StoredPairing, isFresh: Bool
    ) async -> PumpComparison {
        PumpComparison(
            madeAt: waiting.madeAt, restore: PumpRestore(backup: waiting.pump, pump: await session.state),
            peripheralID: pairing.peripheralID, model: pairing.model, isFresh: isFresh)
    }

    /// Why nothing may be written to the pump now, or nil. Asked before every write.
    private func restoreHold(_ shown: PumpComparison, _ group: PumpRestore.Group) async -> String? {
        guard pairing?.peripheralID == shown.peripheralID else { return "Another pump is paired now." }
        guard pump.link == .connected else { return "The pump isn’t connected." }
        guard sceneActive == true else { return "faBolus was closed or left." }
        guard AccessPolicy.evaluate(group.gatedWrite, surface: .phoneUI, context: access).allowed else {
            return "faBolus is view only, or doesn’t set this on this pump."
        }
        if await bolusGoingOrUnsettled() {
            return "A bolus is under way, or its outcome isn’t known yet. Settle it first."
        }
        return nil
    }

    /// Restores one group the user confirmed as `item` of `shown`. Returns how it ended and the comparison as it is now.
    public func restoreToPump(_ item: PumpRestore.Item, of shown: PumpComparison) async -> (
        PumpRestoreEnd, PumpComparison
    ) {
        guard !restoringPump, !backingUp else { return (.notStarted("faBolus is busy with another change."), shown) }
        restoringPump = true
        defer { restoringPump = false }
        var read = shown
        let end = await runRestore(item, of: shown) { read = $0 }
        return (end, read)
    }

    private func runRestore(
        _ item: PumpRestore.Item, of shown: PumpComparison, _ report: (PumpComparison) -> Void
    ) async -> PumpRestoreEnd {
        let group = item.group
        if let hold = await restoreHold(shown, group) { return .notStarted(hold) }
        guard var (now, readAt) = await readAgain(shown, group) else {
            return .notStarted("The pump’s settings couldn’t be read.")
        }
        report(now)
        // Exactly what the user confirmed, by a read made after they did.
        guard now.restore.backup == shown.restore.backup, now.restore.item(group) == item, item.next != nil else {
            return .changed
        }
        var written = 0
        // Each write leaves one row fewer to settle, so this is far past any group's: it only bounds a pump that keeps
        // changing what it reports.
        while written < 100 {
            let current = now.restore.item(group)
            guard let step = current.next else {
                switch current.status {
                case .same: return .done(leftOut: nil)
                case .blocked(let why): return .done(leftOut: why)
                // Only what the pump reports counts as restored.
                default: return .stopped("The pump’s settings couldn’t be read back.", written: written)
                }
            }
            if let hold = await restoreHold(shown, group) { return .stopped(hold, written: written) }
            guard self.now.timeIntervalSince(readAt) < Self.restoreStepLimit else {
                return .stopped("It took too long, so nothing more was sent.", written: written)
            }
            let problem = await write(step, readSince: readAt)
            // Read whatever the answer was: a write whose answer went missing may have been made.
            guard let next = await readAgain(shown, group) else {
                return .stopped(
                    (problem.map { $0 + " " } ?? "")
                        + "The pump’s settings couldn’t be read back, so what it has isn’t known.",
                    written: written)
            }
            (now, readAt) = next
            report(now)
            if let problem { return .stopped(problem, written: written) }
            guard current.isSettled(by: now.restore.item(group)) else {
                return .stopped("The pump took a change but reports something else.", written: written)
            }
            written += 1
        }
        return .stopped("The pump’s settings kept changing.", written: written)
    }

    /// Reads `group` again and waits for this model's copy of the pump to have it, since the saves judge by that copy.
    private func readAgain(
        _ shown: PumpComparison, _ group: PumpRestore.Group
    ) async -> (PumpComparison, readAt: Date)? {
        guard let pairing, pairing.peripheralID == shown.peripheralID else { return nil }
        let start = now
        guard await session.readForRestore([group]) else { return nil }
        let state = await session.state
        for _ in 0..<200 where !Self.receipts(pump, reach: state) { await environment.wait(0.05) }
        guard Self.receipts(pump, reach: state) else { return nil }
        let waiting = BackupKeeping.Waiting(madeAt: shown.madeAt, pump: shown.restore.backup)
        return (await comparison(waiting, pairing, isFresh: true), start)
    }

    private static func receipts(_ copy: PumpState, reach state: PumpState) -> Bool {
        func receipts(_ s: PumpState) -> [Date?] {
            [
                s.maxBolusUnits?.receivedAt, s.maxBasalUnitsPerHour?.receivedAt, s.personalProfiles?.receivedAt,
                s.controlIQ?.receivedAt, s.controlIQSettings?.receivedAt, s.sleepSchedules?.receivedAt,
                s.pumpSettings?.receivedAt, s.cgmGlucoseAlerts?.receivedAt, s.cgmRateAlerts?.receivedAt,
                s.cgmOutOfRangeAlert?.receivedAt, s.reminders?.receivedAt, s.alertSnooze?.receivedAt,
                s.pumpSounds?.receivedAt, s.cgmAlertSound?.receivedAt, s.quickBolus?.receivedAt
            ]
        }
        return zip(receipts(copy), receipts(state)).allSatisfy { mine, its in
            guard let its else { return true }
            return mine.map { $0 >= its } ?? false
        }
    }

    /// Makes one write through the save its settings screen uses. Nil when the pump took it, else why not.
    private func write(_ step: PumpRestore.Step, readSince: Date) async -> String? {
        func problem(_ succeeded: Bool, _ message: String) -> String? { succeeded ? nil : message }
        switch step {
        case .limits(let change):
            let result = await saveDeliveryLimits(change)
            return problem(result.succeeded, result.message)
        case .profile(let write):
            let result = await saveProfile(write)
            return problem(result.succeeded, result.message)
        case .controlIQ(let change):
            let result = await saveControlIQSettings(change)
            return problem(result.succeeded, result.message)
        case .sleepSchedule(let slot, let schedule):
            let result = await saveSleepSchedule(slot: slot, schedule)
            return problem(result.succeeded, result.message)
        case .sounds(let snooze, let sounds, let cgm):
            let result = await savePumpSounds(snoozeMinutes: snooze, sounds: sounds, cgm: cgm, readSince: readSince)
            return problem(result.succeeded, result.message)
        case .buttonBolus(let change):
            let result = await saveQuickBolus(change)
            return problem(result.succeeded, result.message)
        default:
            let result = await writeAlert(step, readSince: readSince)
            return problem(result.succeeded, result.message)
        }
    }

    private func writeAlert(_ step: PumpRestore.Step, readSince: Date) async -> PumpAlertsResult {
        switch step {
        case .alarms(let alarms):
            return await savePumpAlarms(
                lowInsulinUnits: alarms.lowInsulinThresholdUnits, autoOffEnabled: alarms.autoOffEnabled,
                autoOffHours: alarms.autoOffHours, readSince: readSince)
        case .glucoseAlert(let kind, let alert):
            return await saveCGMGlucoseAlert(
                kind, enabled: alert.enabled, thresholdMgdl: alert.thresholdMgdl, repeatMinutes: alert.repeatMinutes,
                readSince: readSince)
        case .rateAlert(let kind, let alert):
            return await saveCGMRateAlert(
                kind, enabled: alert.enabled, mgdlPerMinute: alert.mgdlPerMinute, readSince: readSince)
        case .outOfRangeAlert(let alert):
            // Turning it off was named among the cautions of the group the user confirmed.
            return await saveCGMOutOfRangeAlert(
                enabled: alert.enabled, minutes: alert.minutes, confirmedOff: true, readSince: readSince)
        case .glucoseReminder(let kind, let enabled, let threshold, let minutes):
            return await saveGlucoseReminder(
                kind, enabled: enabled, thresholdMgdl: threshold, minutes: minutes, readSince: readSince)
        case .mealReminder(let index, let enabled, let start, let minutes, let days):
            return await saveMealReminder(
                index: index, enabled: enabled, startMinute: start, minutes: minutes, days: days, readSince: readSince)
        case .siteReminder(let enabled, let days, let minute):
            return await saveSiteReminder(enabled: enabled, days: days, minuteOfDay: minute, readSince: readSince)
        case .limits, .profile, .controlIQ, .sleepSchedule, .sounds, .buttonBolus:
            return PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.notSent, sent: false)
        }
    }
}
