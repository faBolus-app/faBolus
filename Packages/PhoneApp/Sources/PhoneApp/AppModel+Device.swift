import Foundation
import GlucoseSources
import faBolusCore

// MARK: - Tabs

extension AppModel {
    /// The phone may bolus: not read-only, and a pump that takes a dose (or none paired yet, so the screen
    /// is there to learn). A screenless pump's own screens follow its capabilities the same way.
    public var showsBolusTab: Bool {
        !settings.phoneReadOnly && (pairing == nil || display.capabilities.canDeliverBolus)
    }

    /// The words that send the user to the pump, for the paired pump's capabilities.
    public var pumpWording: PumpWording { PumpWording(display.capabilities) }
}

// MARK: - Erasing on-device data

extension AppModel {
    public enum EraseResult: Sendable, Equatable {
        case erased
        case refused(String)
    }

    /// While a bolus is in flight or unresolved, nothing is erased.
    private func eraseBlocked() async -> String? {
        await bolusGoingOrUnsettled() ? pumpWording.eraseRefusal : nil
    }

    /// A bolus the pump reports going, connected and in a recent read, or one the ledger has in flight (an
    /// extended bolus's later part too, which blocks no bolus all now) or blocks on: in progress, or with an
    /// outcome nobody has settled. An old reading of a bolus going says nothing about now: one on a pump that
    /// has since died would otherwise hold it forever.
    func bolusGoingOrUnsettled() async -> Bool {
        if pump.link == .connected,
            case .inProgress? = display.bolusState?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)
        {
            return true
        }
        if await ledger.ledger.allEntries.contains(where: \.blocksNewBolus) { return true }
        switch await ledger.block {
        case .bolusInProgress, .unknownOutcome: return true
        default: return false
        }
    }

    /// Deletes the history on this phone: glucose, boluses, carbs and the logbook. The pump pairing and
    /// the CGM account are kept, and so is what a Nightscout site already has. The bolus ledger is never
    /// erased: it is what keeps an unknown outcome blocking.
    public func eraseHistory() async -> EraseResult {
        if let refusal = await eraseBlocked() { return .refused(refusal) }
        // The session's logbook first, under its history lock, so a page being saved now can't bring it back.
        await session.clearLogbook()
        historyStore?.clear()
        await nightscout.cancelFill()
        await deletePumpLog()
        logbook = []
        liveGlucose = []
        iobHistory = []
        reloadHistory()
        diagnosticsHistory.erase()
        events.erase()
        return .erased
    }

    /// Everything `eraseHistory` deletes, plus the pump's pairing, the Dexcom Share account and the Nightscout
    /// connection.
    /// `chargingPadWarned`: the user was shown `unpairWarning` (`forgetPump`).
    public func fullReset(chargingPadWarned: Bool = false) async -> EraseResult {
        if let refusal = await eraseBlocked() { return .refused(refusal) }
        // Forgotten first: a pump with no screen is refused while a bolus is in flight, or before the user has
        // seen the charging-pad warning (`forgetPump`), and then nothing is reset.
        if let refusal = await forgetPump(chargingPadWarned: chargingPadWarned) { return .refused(refusal) }
        await selectBackupSource(nil)
        try? environment.glucoseSources.account.clear()
        dexcomAccountChanged()
        await nightscout.disconnect()
        // The pump's settings kept for the backups. The backups themselves are the user's files, and stay.
        automaticBackup.turnOff()
        keepBackup { $0 = BackupKeeping() }
        return await eraseHistory()
    }
}
