import Alerts
import DexcomG6
import Foundation
import GlucoseSources
import PumpSession
import RemoteHost
import WatchLink
import StatusContent
import faBolusCore

// MARK: - Bolus

extension AppModel {
    /// The calculator's suggestion for the bolus screen, from what's shown now. A dose is composed again
    /// from fresh pump reads on confirm (`composePhoneDose`), and the composer asks if that moved it.
    public func recommendation(carbsGrams: Double, glucoseMgdl: Int?) -> DoseRecommendation {
        recommendation(.carbs(grams: carbsGrams), glucoseMgdl: glucoseMgdl)
    }

    public func recommendation(_ food: CalculatorFood, glucoseMgdl: Int?) -> DoseRecommendation {
        DoseComposer.recommend(food, glucoseMgdl: glucoseMgdl, context: screenContext)
    }

    /// Carbs are off on the pump, as last read: the bolus screen's food entry is insulin units.
    public var screenCarbsOff: Bool { display.bolusCalculator?.value.carbsOff == true }

    /// The bolus screen's stale reading may still be included: Confirm asks about it. Otherwise a carb dose
    /// without a current reading is carbs only, with nothing to ask.
    public var staleReadingIncludable: Bool { DoseComposer.mayIncludeStaleReading(screenContext) }

    /// Why the pump says its CGM reading shouldn't correct a dose, for the bolus screen: the dose is then
    /// carbs only, with nothing asked at Confirm (`.cgmStateNotRead` only until the state arrives).
    public var screenGlucoseCaution: PumpGlucoseCaution? { display.glucoseCaution() }

    /// Whether the dashboard offers to cancel a bolus: the pump reports one in progress, or the last one sent is
    /// still in flight. On a pump with no screen, also whenever the ledger blocks for anything but a missing
    /// store, or holds a bolus that may still run (`cancellableBoluses`), since nothing else can stop a bolus:
    /// after a relaunch, an extended bolus's later part runs with no status the app follows, and nothing in
    /// memory says a bolus was sent; a record that can't be read or saved may hide one; and a later part running
    /// alone blocks no bolus all now. A cancel with nothing running says so.
    public var offersBolusCancel: Bool {
        if case .inProgress = display.bolusState?.value { return true }
        if let o = latestOutcome?.outcome, o.isInFlight { return true }
        guard display.capabilities.unknownOutcome == .pumpRecordsThenClearInApp else { return false }
        // An extended bolus's later part running alone blocks no bolus all now, and the latest outcome may be
        // another bolus's: the ledger's boluses that may still run keep the cancel.
        if !cancellableBoluses.isEmpty { return true }
        switch bolusBlock {
        case .unknownOutcome?, .bolusInProgress?, .ledgerUnreadable?, .outcomeNotSaved?: return true
        case .noDurableStore?, nil: return false
        }
    }

    /// The extended bolus the review may offer for `dose`, from what's shown now: `nil` when the pump doesn't
    /// take one, one is already being delivered, or the food's insulin is too little to spread. The composer
    /// checks the choice again.
    public func extendedOffer(for dose: ComposedDose) -> ExtendedOffer? {
        DoseComposer.extendedOffer(
            for: dose,
            context: DoseContext(
                pump: display, access: settings.access(capabilities: display.capabilities), bolusBlock: bolusBlock,
                inputsRequestedAt: .distantPast, lastDeliveryAt: nil, remoteSizeLimitUnits: nil, freshness: freshness,
                now: now, extendedBolusRunning: extendedBolusRunning))
    }

    private var screenContext: DoseContext {
        DoseContext(
            pump: display, access: access, bolusBlock: bolusBlock, inputsRequestedAt: .distantPast,
            lastDeliveryAt: nil, remoteSizeLimitUnits: nil, freshness: freshness, now: now,
            extendedBolusRunning: extendedBolusRunning)
    }

    /// Reads the dose inputs fresh from the pump and composes the phone's dose. The screen shows any prompt
    /// and composes again with the answer; `deliver` sends a `.deliver` dose.
    public func composePhoneDose(_ entry: PhoneDoseEntry) async -> PhoneDoseDecision {
        let preparation = await session.prepareDose()
        let (merged, _, _) = GlucoseArbiter.merge(
            pumpState: preparation.pump, pumpHistory: [], source: backup, thresholds: preparation.freshness,
            now: preparation.now)
        return DoseComposer.composePhone(
            entry,
            context: preparation.context(
                pump: merged, access: settings.access(capabilities: preparation.pump.capabilities),
                remoteSizeLimitUnits: nil, oddCarbs: settings.oddCarbs))
    }

    /// Reads the dose inputs fresh from the pump and composes a Live Activity dose as the remote it is: the
    /// remote rules, the remote size limit, and the confirmations as a refusal the Live Activity asks about.
    /// A `.deliver` dose goes to `deliver`, as the phone's does.
    func composeLiveActivityDose(_ request: RemoteDoseRequest) async -> RemoteDoseDecision {
        let preparation = await session.prepareDose()
        let (merged, _, _) = GlucoseArbiter.merge(
            pumpState: preparation.pump, pumpHistory: [], source: backup, thresholds: preparation.freshness,
            now: preparation.now)
        return DoseComposer.composeRemote(
            request, ledger: preparation.ledger,
            context: preparation.context(
                pump: merged, access: settings.access(capabilities: preparation.pump.capabilities),
                remoteSizeLimitUnits: settings.remoteBolusLimitUnits, oddCarbs: settings.oddCarbs))
    }

    public func deliver(_ dose: ComposedDose) async -> DeliveryResult {
        let result = await session.deliver(dose)
        await refreshBolusBlock()
        if case .started(let key, let returned) = result {
            // The session's answer can be older than an outcome its events already recorded (a short bolus
            // that finished meanwhile): the ledger's is the one shown, never "Delivering" for good.
            let outcome = await ledger.ledger.outcome(key) ?? returned
            latestOutcome = BolusStatus(key: key, outcome: outcome, requestedUnits: dose.units, at: now)
        }
        return result
    }


    /// Never gated.
    public func cancelBolus() async -> CancelResult { await session.cancelBolus() }

    /// Cancels the one bolus `bolusId` names, never another (`cancellableBoluses`). Never gated either.
    public func cancelBolus(bolusId: Int) async -> CancelResult { await session.cancelBolus(onlyIf: bolusId).result }

    /// Two boluses may be going (`PumpSession.extendedBolusMayBeRunning`): a remote's cancel is then aimed.
    func extendedBolusMayBeRunning() async -> Bool { await session.extendedBolusMayBeRunning() }

    /// A cancel that names the bolus it went to, and for a retry, goes only to `expected`
    /// (`PumpSession.cancelBolus(onlyIf:)`).
    public func cancelBolus(onlyIf expected: Int?) async -> (result: CancelResult, bolusId: Int?) {
        await session.cancelBolus(onlyIf: expected)
    }

    /// A cancel for one request's bolus only, at whatever stage it is (`PumpSession.cancelBolus(for:)`).
    func cancelBolus(for key: RemoteBolusLedger.Key) async -> (result: CancelResult, bolusId: Int?) {
        await session.cancelBolus(for: key)
    }

    /// The phone's bolus screen opened: the session tells the pump the user is interacting.
    public func bolusScreenOpened() async { await session.bolusScreenOpened() }

    /// The user checked the pump: the unknown outcomes they were shown (`shown`, from `unresolvedOutcomes()`
    /// when they asked to confirm) stop blocking. They stay unknown, and history can still settle them.
    /// One that became unknown since, or came from a record adopted since, still blocks, to be seen in turn.
    public func confirmUnknownOutcomesOnPump(_ shown: [RemoteBolusLedger.Key]) async {
        do { try await ledger.confirmOnPump(shown, now: now) } catch {
            AppErrors.note("confirm on pump not saved", error)
        }
        await refreshBolusBlock(tellingAlerts: true)
    }

    /// Why an unreadable bolus record wasn't replaced (`confirmUnreadableRecordOnPump`).
    public enum UnreadableRecordRefusal: Sendable, Equatable {
        /// The pump couldn't be read just now, or the read is no longer fresh.
        case pumpNotRead
        /// The pump reports a bolus running, an extended bolus's later part included.
        case bolusRunning
    }

    /// The user checked the pump for a bolus record that can't be read: it's replaced by a fresh one, so
    /// bolusing can go on. A record that reads by now is adopted instead, and its unknown outcomes show to
    /// be confirmed one by one, as any others.
    ///
    /// A pump with no screen of its own has nothing for the user to check: it is read now instead, and the
    /// record is replaced only once that read shows no bolus running, an extended bolus's later part
    /// included, while the read is fresh. The record that knew of a bolus is gone, so the pump's word is all
    /// there is, and a new bolus must never start beside one still running. Returns why it was refused.
    @discardableResult
    public func confirmUnreadableRecordOnPump() async -> UnreadableRecordRefusal? {
        if display.capabilities.unknownOutcome == .pumpRecordsThenClearInApp {
            guard let pump = await session.readForUnknownOutcomeReview(readingExtended: true),
                now.timeIntervalSince(pump.readAt) <= PumpRecordsReview.usableFor, pump.readAt <= now
            else { return .pumpNotRead }
            guard pump.runningBolusIds.isEmpty else { return .bolusRunning }
        }
        do { try await ledger.confirmUnreadableOnPump() } catch {
            AppErrors.note("unreadable record not replaced", error)
        }
        await refreshBolusBlock(tellingAlerts: true)
        return nil
    }

    /// On a pump with no screen, what the user compares an unknown outcome with before clearing its block:
    /// the unknown outcomes still blocking, and the pump's last bolus and IOB read just now. `nil` when the
    /// pump isn't one whose block is cleared in the app, or it couldn't be read: then nothing can be cleared.
    public func reviewUnknownOutcomes() async -> UnknownOutcomeReview? {
        guard display.capabilities.unknownOutcome == .pumpRecordsThenClearInApp else { return nil }
        let unresolved = await ledger.ledger.unresolved
        let extended = unresolved.contains { if case .extended = $0.request.shape { true } else { false } }
        guard !unresolved.isEmpty, let pump = await session.readForUnknownOutcomeReview(readingExtended: extended)
        else { return nil }
        return UnknownOutcomeReview(outcomes: unresolved, pump: pump)
    }

    /// The user cleared the unknown outcomes `review` showed, beside its fresh read of the pump: they stop
    /// blocking and stay unknown, for the pump's records to settle later. Refused (false) on a pump with its
    /// own screen, which is checked there (`confirmUnknownOutcomesOnPump`); once the read is no longer fresh,
    /// so a review left open never clears on an old reading; and while the pump names one of them as running,
    /// so a new bolus never goes while it may still deliver.
    @discardableResult
    public func clearUnknownOutcomesInApp(_ review: UnknownOutcomeReview) async -> Bool {
        guard display.capabilities.unknownOutcome == .pumpRecordsThenClearInApp,
            now.timeIntervalSince(review.pump.readAt) <= PumpRecordsReview.usableFor,
            review.pump.readAt <= now, !review.stillRunning
        else { return false }
        await confirmUnknownOutcomesOnPump(review.outcomes.map(\.key))
        return true
    }

    /// Reads the ledger's block again. Any read of the ledger (by the session too) may adopt a record that
    /// couldn't be read before, so the alerts are told whenever the record's readability differs from what
    /// they were last told, whoever's read adopted it: then its unknown outcomes show and block, and the
    /// unreadable banner goes. `tellingAlerts` tells them whatever changed (the user confirmed on the pump).
    func refreshBolusBlock(tellingAlerts: Bool = false) async {
        bolusBlock = await ledger.block
        let record = await ledger.ledger
        extendedBolusRunning = record.extendedInFlight
        // Being delivered, or on a pump with no screen of its own unknown, not cleared and recent enough to still
        // run by its own times: nothing but the app can stop it. One per bolus ID, the newest.
        let screenless = display.capabilities.unknownOutcome == .pumpRecordsThenClearInApp
        var cancellable: [CancellableBolus] = []
        for entry in record.allEntries.reversed() {
            guard let bolusId = entry.bolusId, !cancellable.contains(where: { $0.bolusId == bolusId }) else {
                continue
            }
            var mayRun = entry.outcome == .accepted || entry.outcome == .delivering
            if screenless, entry.outcome.isUnknown { mayRun = entry.mayStillRun(now: now) }
            guard mayRun else { continue }
            cancellable.insert(CancellableBolus(key: entry.key, bolusId: bolusId, shape: entry.request.shape), at: 0)
        }
        if cancellable != cancellableBoluses { cancellableBoluses = cancellable }
        let unreadable = bolusBlock == .ledgerUnreadable
        guard tellingAlerts || alertsToldLedgerUnreadable != unreadable else { return }
        alertsToldLedgerUnreadable = unreadable
        await alerts.ledgerChanged()
    }

    /// The ledger's unknown outcomes still blocking, for the banner that offers to confirm them.
    public func unresolvedOutcomes() async -> [RemoteBolusLedger.Entry] { await ledger.ledger.unresolved }
}

// MARK: - Alerts

extension AppModel {
    /// Clear a pump alert from the phone (or the "Try clearing from phone" trial). Dismissing an alert that
    /// repeats until acknowledged acknowledges it too: the user has seen it, so its repeat and alarm stop now,
    /// whatever the pump answers. Nil when nothing was sent: a clear of it is already under way.
    public func dismiss(_ alert: PumpAlert) async -> DismissOutcome? {
        let identifier = AlertEngine.pumpAlertIdentifier(alert)
        if alertSnapshot?.active.contains(where: { $0.identifier == identifier && $0.repeatsUntilAcknowledged }) == true
        {
            await alerts.acknowledge(identifier)
        }
        return await sendClear(alert)
    }

    /// The phone is sending the pump a clear of `alert` now (the Alerts tab's Clear or Dismiss, the full-screen
    /// alarm's Acknowledge), so its row offers no other until that's answered.
    public func alertClearUnderWay(_ alert: PumpAlert) -> Bool {
        alertClearsUnderWay.contains(AlertEngine.pumpAlertIdentifier(alert))
    }

    /// Sends the pump the clear of `alert` and keeps how it went for the alert's row, which says nothing while
    /// the clear is under way. One at a time per alert: a second, sent once the first has cleared it, would be
    /// refused for an alert that's gone. Nil when one is already under way, and nothing is sent.
    func sendClear(_ alert: PumpAlert) async -> DismissOutcome? {
        let identifier = AlertEngine.pumpAlertIdentifier(alert)
        guard alertClearsUnderWay.insert(identifier).inserted else { return nil }
        defer { alertClearsUnderWay.remove(identifier) }
        alertClearOutcomes[identifier] = nil
        let outcome = await session.dismiss(alert)
        // An alert the pump no longer reports keeps no result: one raised again on the same bit would open with it.
        let showing = pump.alerts?.value.contains { AlertEngine.pumpAlertIdentifier($0) == identifier } ?? false
        if showing { alertClearOutcomes[identifier] = outcome }
        return outcome
    }

    /// What `alert`'s row says after the phone's last clear of it, when that didn't clear it.
    public func alertClearMessage(_ alert: PumpAlert) -> String? {
        alertClearOutcomes[AlertEngine.pumpAlertIdentifier(alert)].flatMap {
            AlertClearOffer.message(after: $0, wording: pumpWording)
        }
    }

    /// An alert the pump no longer reports takes its clear's result with it, so one raised again on the same bit
    /// starts with nothing said.
    func forgetGoneAlertClearOutcomes() {
        guard !alertClearOutcomes.isEmpty else { return }
        let showing = Set((pump.alerts?.value ?? []).map(AlertEngine.pumpAlertIdentifier))
        alertClearOutcomes = alertClearOutcomes.filter { showing.contains($0.key) }
    }

    /// How long a notification's Clear waits for the pump: a background launch has about 30 s.
    static let notificationClearWait: TimeInterval = 20

    /// "Clear" on a pump alert's notification. The app may have just been launched for it, with no link
    /// yet, so the clear waits (bounded) for the pump, then goes the same way as the app's button. When it
    /// doesn't clear the alert, the user is told to clear it on the pump: the notification they acted on
    /// is gone.
    public func clearFromNotification(_ alert: PumpAlert) async -> DismissOutcome {
        let outcome = await session.dismiss(alert, waitingForLinkUpTo: Self.notificationClearWait)
        if outcome != .cleared { await alerts.pumpClearFailed(alert) }
        return outcome
    }

    public func alertPolicy() async -> AlertPolicy { await alerts.policy }

    /// The developer retest setting: the commands this pump is recorded not to answer or that are sitting
    /// out, and forgetting that so a command is tried again.
    public func retestableCommands() async -> [PumpSession.RetestableCommand] { await session.retestableCommands() }

    public func retest(_ command: PumpSession.RetestableCommand) async { await session.retest(command.key) }

    public func setAlertPolicy(_ policy: AlertPolicy) async {
        await alerts.setPolicy(policy)
        await checkMissedMeal()
    }

    /// The user acknowledged an alert (its notification, its alarm's Stop, or the app): it stops repeating and
    /// sounding. `identifier` may be the alert's or its repeat's.
    public func acknowledgeAlert(_ identifier: String) async { await alerts.acknowledge(identifier) }

    /// Acknowledge in the app's list of alerts that repeat. On a pump acknowledged on Dismiss (one with no screen of
    /// its own), acknowledging a pump alert there is dismissing it: the pump is sent its acknowledgement too.
    /// Anything else is acknowledged in the app only.
    public func acknowledgeFromApp(_ identifier: String) async -> DismissOutcome? {
        let base = AlertEngine.repeatedIdentifier(identifier)
        if pump.capabilities.acknowledgesAlertsOnDismiss,
            let pumpAlert = alertSnapshot?.active.first(where: { $0.identifier == base })?.pumpAlert,
            pumpAlert.remoteClear == .available
        {
            await alerts.acknowledge(base)
            return await session.dismiss(pumpAlert)
        }
        await alerts.acknowledge(identifier)
        return nil
    }

    /// Ask iOS to let faBolus sound alarms (AlarmKit), if it hasn't asked.
    public func requestAlarmPermission() async { await alerts.requestAlarmAuthorization() }

    /// The most the paired pump lets alerts escalate. A t:slim sounds its own alarms, so it is `.none` and
    /// nothing repeats; settings show the repeat and alarm settings only above that.
    public var alertEscalationCeiling: AlertEscalation { pump.capabilities.maxAlertEscalation }

    /// Tells the alerts the paired pump's ceiling once its model is known. An unknown model (a launch before
    /// the first read) says nothing: the alerts keep the ceiling they saved, so an alarm sounding when the
    /// app relaunched isn't stopped and started again. A pump that may sound alarms asks for alarm
    /// permission once.
    func alertCeilingChanged() async {
        guard pump.model != .unknown else { return }
        let ceiling = alertEscalationCeiling
        await alerts.escalationCeilingChanged(ceiling)
        // Asked once the note that says why has been read (`screenlessNoteRead`), never over it.
        if ceiling == .critical, settings.screenlessNoteShown { await alerts.requestAlarmAuthorization() }
    }

    /// The user read the note about their pump having no screen: iOS is asked for alarms now.
    public func screenlessNoteRead() async {
        settings.screenlessNoteShown = true
        await alertCeilingChanged()
    }
}

// MARK: - Pairing

extension AppModel {
    public func scanForPumps() async {
        pumpsFound = []
        pumpSignal = [:]
        linkFailure = nil
        await session.scanForPairing()
    }

    /// Pairing left without pairing (a pairing under way is abandoned): the paired pump reconnects.
    public func endPairingScan() async { await session.endPairingScan() }

    /// Pairs with `pump`. `leavingUnsettledBolus` replaces a paired pump with no screen of its own that can't be
    /// reached though a bolus on it is unsettled, after the user was warned (`leavePumpBlock`).
    ///
    /// Another pump in place of a paired one that is told to unpair (a Mobi) is paired only once that pump is let
    /// go as the unpair button lets it go (`leaveForAnotherPump`), `chargingPadWarned` meaning the same. Returns
    /// why it wasn't let go, with nothing paired; nil once pairing has started. A code the new pump can't take is
    /// refused before the paired pump is let go, and so is a second pairing while one lets the paired pump go.
    @discardableResult
    public func pair(
        _ pump: FoundPump, code: String, leavingUnsettledBolus: Bool = false, chargingPadWarned: Bool = false
    ) async throws(PumpSession.PairingRefusal) -> String? {
        let replacing = pairingLetsGoOfPairedPump(for: pump)
        if replacing {
            // Set before the first suspension, so a second call can't pass this check meanwhile.
            guard !lettingGoOfPump else { return PumpWording.unpairUnderWay }
            lettingGoOfPump = true
        }
        defer { if replacing { lettingGoOfPump = false } }
        linkFailure = nil
        // Pairing the same pump again changes nothing on it: what a Focus or a Shortcut started there still runs, to be
        // stopped as it ends, and the sounds a Focus set are still to be put back.
        let samePump = pairing?.peripheralID == pump.peripheralID
        if replacing {
            if let refusal = await session.pairingRefusal(advertisedName: pump.name, code: code) { throw refusal }
            if let refusal = await leaveForAnotherPump(
                leavingUnsettledBolus: leavingUnsettledBolus, chargingPadWarned: chargingPadWarned)
            {
                return refusal
            }
            // A failure of the paired pump's link while it was let go says nothing about the new pump's.
            linkFailure = nil
        }
        try await session.pair(
            peripheralID: pump.peripheralID, advertisedName: pump.name, code: code,
            leavingUnsettledBolus: leavingUnsettledBolus)
        pairing = await session.pairing
        if !samePump {
            forgetControlIQFocusPump()
            forgetPumpSoundsFocusPump()
        }
        return nil
    }

    /// Whether pairing `found` first lets the paired pump go as the unpair button does (`leaveForAnotherPump`): it
    /// is another pump than the paired one, and the paired one is told to unpair (a Mobi). The pairing sheet uses
    /// the same rule, so it knows when the paired pump's link coming back isn't the new pump pairing. The
    /// charging-pad warning follows `UnpairAdvisory` instead; the two pick out the same pump (a Mobi) today, and a
    /// pump one day in only one of them is safe either way: let go unwarned when it needs no pad, or warned and
    /// replaced the old way when it isn't told.
    public func pairingLetsGoOfPairedPump(for found: FoundPump) -> Bool {
        guard let paired = pairing, found.peripheralID != paired.peripheralID else { return false }
        return paired.model.capabilities.managementActions.contains(.unpairOnPump)
    }

    /// Unpairs the paired pump before another is paired in its place, as the unpair button does (the same
    /// refusals, AccessPolicy deciding whether the pump is told, and forgotten whatever it answers). The pairing
    /// scan closed its link, so one that may be told and can be reached (`pumpRecentlyReachable`) is reconnected
    /// first, for up to `replaceReconnectWait`, and told only once that connection has read that it runs no bolus.
    /// One the read finds a bolus on, an extended bolus's later part included, is refused. One that can't be
    /// reached, doesn't come back in time or can't be read is forgotten with nothing sent. Returns why it wasn't
    /// let go, with nothing sent or forgotten.
    private func leaveForAnotherPump(leavingUnsettledBolus: Bool, chargingPadWarned: Bool) async -> String? {
        // Checked before the link is opened again, so a refusal leaves the pump as the scan left it.
        if let refusal = await forgetRefusal(
            leavingUnsettledBolus: leavingUnsettledBolus, chargingPadWarned: chargingPadWarned, replacing: true)
        {
            return refusal
        }
        var tell = false
        if AccessPolicy.evaluate(.unpairOnPump, surface: .phoneUI, context: access).allowed, pumpRecentlyReachable {
            switch await session.reconnectToPairedPump(waitingUpTo: Self.replaceReconnectWait) {
            case .runsNoBolus: tell = true
            // Refused here: a later part only ExtendedBolusStatus names is nothing the session's own check sees.
            case .runsBolus: return PumpWording.pairOtherRefusal
            case .notRead: tell = false
            }
        }
        return await letGo(
            leavingUnsettledBolus: leavingUnsettledBolus, chargingPadWarned: chargingPadWarned, tellingThePump: tell,
            replacing: true)
    }

    /// How long pairing another pump waits for the paired one to come back so it can be told to unpair: the time
    /// allowed for a connection and its authentication, so a pump in range has one whole attempt, and no longer, so
    /// the pairing sheet isn't held for a pump that has gone.
    static let replaceReconnectWait: TimeInterval = 35

    /// What stands in the way of leaving the paired pump, by unpairing it or pairing another.
    public enum LeavePumpBlock: Sendable, Equatable {
        /// A bolus only this app can stop or settle is on a pump with no screen of its own that is connected:
        /// it is stopped, finished or reviewed first.
        case bolusOnReachablePump
        /// The same, on a pump that can't be reached, dead or lost: it may be left after a warning, the ledger
        /// keeping the bolus blocking new ones.
        case bolusOnUnreachablePump
    }

    /// Whether the paired pump may be left now (`LeavePumpBlock`); nil when nothing stands in the way. A t:slim's
    /// own screen stops and shows its boluses, so it is never held.
    public func leavePumpBlock() async -> LeavePumpBlock? {
        guard display.capabilities.controls == .phoneIsDisplay, await bolusGoingOrUnsettled() else { return nil }
        return pumpRecentlyReachable ? .bolusOnReachablePump : .bolusOnUnreachablePump
    }

    /// The pump is linked, or answered a status read within `reachableWindow`: a link that is only reconnecting
    /// doesn't make a pump that answered minutes ago dead or lost. A connection attempt to a pump that is gone
    /// can wait without end, so a pump that hasn't answered for longer counts as unreachable whatever the link
    /// says, and so does one that rejects faBolus's pairing: its bolus can't be stopped or read until it is
    /// paired again, which is never held (`pairingBlock(for:)`).
    var pumpRecentlyReachable: Bool {
        if pump.link == .connected { return true }
        if lastDisconnect == .authenticationFailed { return false }
        guard let heard = display.bolusState?.receivedAt else { return false }
        return now.timeIntervalSince(heard) <= Self.reachableWindow
    }

    /// How long after its last status answer a pump that isn't linked still counts as reachable. Fixed, not the
    /// user's display window: it decides whether leaving a pump with a bolus on it is refused or warned about.
    static let reachableWindow: TimeInterval = 5 * 60

    /// Why pairing can't start now, or nil. Looking for pumps closes the link to the paired one, so it waits while
    /// that link is up and a bolus only faBolus can stop or settle is on a pump with no screen of its own. A link
    /// that is down closes nothing, and the pump picked is checked then (`pairingBlock(for:)`).
    public func pairingScanBlock() async -> String? {
        guard display.capabilities.controls == .phoneIsDisplay, pump.link == .connected,
            await bolusGoingOrUnsettled()
        else { return nil }
        return PumpWording.pairWhileLinkedRefusal
    }

    /// What stands in the way of pairing `found`. The paired pump itself (a new code) is never held: it is the
    /// way back to a pump that stopped accepting its pairing, and the bolus on it. Another pump is held as
    /// leaving the paired one is (`leavePumpBlock`).
    public func pairingBlock(for found: FoundPump) async -> LeavePumpBlock? {
        guard found.peripheralID != pairing?.peripheralID else { return nil }
        return await leavePumpBlock()
    }

    /// The warning before the paired pump is unpaired or forgotten, when it goes into pairing mode only on its
    /// charging pad (`UnpairAdvisory`); nil for a pump that pairs from its own screen, or none paired. From the
    /// stored pairing, so a Mobi that isn't connected warns all the same.
    public var unpairWarning: String? {
        pairing.flatMap { UnpairAdvisory.chargingPadWarning(for: $0.model) }
    }

    /// The warning before pairing `found` in place of the paired pump (`unpairWarning`). Pairing the paired pump
    /// itself again needs none: it was found in pairing mode, so its pad is at hand.
    public func replacingPumpWarning(for found: FoundPump) -> String? {
        found.peripheralID == pairing?.peripheralID ? nil : unpairWarning
    }

    /// What the unpair question says: what forgetting does, how to pair again, and that an unknown outcome outlives it.
    /// Where pairing again needs the charging pad (`unpairWarning`), the first part says so in its own words.
    public var forgetMessage: String {
        let wording = pumpWording
        let again = unpairWarning == nil ? wording.pairingAgain : nil
        return [wording.forgetBody, again, wording.unknownOutcomeOutlivesForgetting].compactMap { $0 }
            .joined(separator: " ")
    }

    /// What the second unpair question says, for a pump asked about twice (a Mobi): the charging pad again, so the last
    /// step before the pump is told shows it too. Nil for a pump asked once.
    public var forgetSecondMessage: String? { pumpWording.forgetSecondQuestion?.body }

    /// Forgets the pump, telling it to unpair first where its capabilities say so (`PumpSession.unpair`). The
    /// ledger is kept: an unknown outcome stays blocking until confirmed on the pump. Returns why it was refused,
    /// or nil once forgotten.
    ///
    /// - Parameters:
    ///   - leavingUnsettledBolus: the user was warned that the pump can't be reached with a bolus on it
    ///     unsettled, and chose to unpair it anyway (`LeavePumpBlock.bolusOnUnreachablePump`).
    ///   - chargingPadWarned: the user was shown `unpairWarning` and went on. Without it, a pump that pairs again
    ///     only on its charging pad isn't unpaired, and the warning comes back instead.
    @discardableResult
    public func forgetPump(leavingUnsettledBolus: Bool = false, chargingPadWarned: Bool = false) async -> String? {
        // Unpairing is always allowed; the policy still decides whether the pump is told.
        await letGo(
            leavingUnsettledBolus: leavingUnsettledBolus, chargingPadWarned: chargingPadWarned,
            tellingThePump: AccessPolicy.evaluate(.unpairOnPump, surface: .phoneUI, context: access).allowed,
            replacing: false)
    }

    /// `forgetPump`, telling the pump only when `tellingThePump`. `replacing`: another pump is being paired in its
    /// place, which words a refusal for the pairing sheet.
    private func letGo(
        leavingUnsettledBolus: Bool, chargingPadWarned: Bool, tellingThePump: Bool, replacing: Bool
    ) async -> String? {
        if let refusal = await forgetRefusal(
            leavingUnsettledBolus: leavingUnsettledBolus, chargingPadWarned: chargingPadWarned, replacing: replacing)
        {
            return refusal
        }
        switch await session.unpair(tellingThePump: tellingThePump, leavingUnsettledBolus: leavingUnsettledBolus) {
        case .forgotten: break
        case .refusedForBolus: return replacing ? PumpWording.pairOtherRefusal : pumpWording.forgetRefusal
        case .alreadyUnderWay: return PumpWording.unpairUnderWay
        }
        await alerts.pairingForgotten()
        await forgetDismissResults()
        pairing = nil
        forgetControlIQFocusPump()
        forgetPumpSoundsFocusPump()
        malfunctionAcknowledgements = [:]
        alertClearOutcomes = [:]
        dexcomUnconfirmedAt = nil
        // Read from that pump: never offered or shown as the next one's.
        pumpDexcomSensorChoices = nil
        pumpStoredG7PairingCode = nil
        maxBolusUnreadSince = nil
        basalLimitUnreadSince = nil
        closedMalfunctionScreens = []
        findMyPumpResult = nil
        findMyPumpLocked = false
        pumpVersionInfo = nil
        pumpVersionReadFailed = false
        logbook = []
        pumpsFound = []
        pumpSignal = [:]
        linkFailure = nil
        lastDisconnect = nil
        connectionUnstable = false
        pump = await session.state
        recompute()
        await settingsChanged()
        return nil
    }

    /// Why `forgetPump` refuses now, before anything is sent or forgotten, or nil. `replacing` words a bolus
    /// refusal for pairing another pump rather than for the unpair button.
    private func forgetRefusal(leavingUnsettledBolus: Bool, chargingPadWarned: Bool, replacing: Bool) async -> String? {
        // A pump with no screen of its own is refused while a bolus goes or its outcome is unsettled, an extended
        // bolus's later part too, which blocks no bolus all now: only this app can stop that bolus or settle it,
        // and forgetting the pump would leave it running hours with nothing to stop it from. A t:slim's own
        // screen can, so it's unchanged. The session checks again itself, with no bolus allowed to start until
        // the pump is forgotten (`PumpSession.unpair`); this adds what the pump last reported. A pump that can't
        // be reached may be left once the user has been warned.
        switch await leavePumpBlock() {
        case .bolusOnReachablePump?: return replacing ? PumpWording.pairOtherRefusal : pumpWording.forgetRefusal
        case .bolusOnUnreachablePump? where !leavingUnsettledBolus: return PumpWording.unreachableBolusBody
        case .bolusOnUnreachablePump?, nil: break
        }
        // Checked here, before anything is sent or forgotten, so no caller can unpair a Mobi without the warning:
        // away from its charging pad it couldn't be paired again, to faBolus or to another app.
        return chargingPadWarned ? nil : unpairWarning
    }

    public func syncHistory() async { await session.syncHistory() }
}

// MARK: - Backup CGM

extension AppModel {
    public var glucoseSources: GlucoseSourceRegistry { environment.glucoseSources }

    /// Starts the selected backup source, once per process. Built in launch so CoreBluetooth can hand back
    /// a Bluetooth source's central on a background relaunch.
    func startBackupSource() async {
        await changeBackupSource { model in
            let registry = model.environment.glucoseSources
            guard model.backupSource == nil, registry.shouldStartSelected(now: model.now),
                let source = registry.makeSelected()
            else { return }
            await model.run(source)
        }
    }

    /// Runs one change of the backup source after any before it. Every start, switch and resume goes
    /// through here, so two can't interleave at their suspensions and leave two sources running (two
    /// pollers, or two Bluetooth centrals on one transmitter), one of them orphaned.
    private func changeBackupSource(_ change: @escaping @MainActor (AppModel) async -> Void) async {
        let previous = backupSwitch
        let next = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await change(self)
        }
        backupSwitch = next
        await next.value
    }

    private func run(_ source: any GlucoseSource) async {
        backupSource = source
        backupSourceID = source.id
        let updates = await source.updates()
        await source.start()
        await updatePrimaryHealth()
        await apply(await source.state)
        await applyTransmitterID()
        backupTask = Task { [weak self] in
            for await state in updates { await self?.apply(state) }
        }
    }

    func apply(_ state: GlucoseSourceState) async {
        let previous = backup?.latest
        noteBackup(state, after: backup)
        backup = state
        if let latest = state.latest, latest != previous, let historyStore {
            historyStore.ingest([latest], priority: backupSource?.priority ?? DexcomShareSource.priority)
        }
        nightscout.backupChanged(state)
        await alerts.backupGlucoseChanged(state)
        for remote in remotes { await remote.host.glucoseChanged() }
        mergeChart()
        recompute()
        publishSurfaces()
    }

    /// Switches the backup source (`nil` for none). One runs at a time.
    public func selectBackupSource(_ id: String?) async {
        await changeBackupSource { await $0.switchBackupSource(to: id) }
    }

    /// The source the settings screen shows as chosen: the running one, or the selected one while it's
    /// held off after repeated unclean starts (then nothing runs, but it's still the choice).
    public var chosenBackupSourceID: String? { backupSourceID ?? glucoseSources.selectedID }

    /// Until when the chosen source is held off after repeated unclean starts; `nil` while it runs.
    public var backupHeldOffUntil: Date? {
        guard backupSourceID == nil, glucoseSources.selectedID != nil, let until = glucoseSources.disabledUntil,
            until > now
        else { return nil }
        return until
    }

    /// A source picked in settings. Picking the one already chosen changes nothing: in particular it
    /// doesn't restart a source that is held off, which a new selection would (its crash bookkeeping
    /// starts over).
    public func backupSourcePicked(_ id: String?) async {
        // Judged in turn, after any change already queued: a quick pick back to the source running isn't
        // dropped because the switch away from it hadn't happened yet.
        await changeBackupSource { model in
            guard id != model.chosenBackupSourceID else { return }
            await model.switchBackupSource(to: id)
        }
    }

    /// Starts the chosen source if its hold after repeated unclean starts has ended while the app kept
    /// running; the launch check runs only at launch. Called when the app becomes active and when the
    /// settings screen opens. Nothing happens while one runs or the hold lasts, nor before launch has
    /// finished: launch makes its own decision for a hold that ended while the app wasn't running.
    public func resumeBackupSourceAfterHold() async {
        guard launched else { return }
        await changeBackupSource { model in
            guard model.backupSource == nil, model.glucoseSources.endHoldIfOver(now: model.now),
                let source = model.glucoseSources.makeSelected()
            else { return }
            await model.run(source)
        }
    }

    /// The process is ending in order: the backup source's recovery policy counts this launch as clean.
    public func willTerminate() {
        if backupSource != nil { environment.glucoseSources.markCleanShutdown() }
        events.add(.app, "ended in order")
        events.flush()
        diagnosticsHistory.save(now: now)
    }

    private func switchBackupSource(to id: String?) async {
        backupTask?.cancel()
        backupTask = nil
        if let old = backupSource {
            await old.stop()
            environment.glucoseSources.markCleanShutdown()
        }
        backupSource = nil
        backupSourceID = nil
        backup = nil
        environment.glucoseSources.select(id)
        if let id, let source = environment.glucoseSources.make(id: id) {
            await run(source)
        } else {
            await alerts.backupGlucoseChanged(nil)
            for remote in remotes { await remote.host.glucoseChanged() }
        }
        mergeChart()
        recompute()
        publishSurfaces()
    }

    /// Saves the Dexcom Share account (a `nil` password keeps the saved one) and polls at once, so a
    /// mistake shows straight away.
    public func saveShareAccount(username: String, password: String?, region: ShareRegion) async throws {
        _ = try environment.glucoseSources.account.save(username: username, password: password, region: region)
        dexcomAccountChanged()
        if let share = backupSource as? PollingGlucoseSource { await share.pollNow() }
    }

    /// The G6 transmitter ID typed in settings; an empty one falls back to the pump's.
    public func setG6TransmitterID(_ text: String?) async throws {
        _ = try environment.glucoseSources.setG6TransmitterID(text)
        await applyTransmitterID()
    }

    /// The G6 source follows the ID typed in settings, else the one the pump reports (its CGM hardware read).
    func applyTransmitterID() async {
        guard let g6 = backupSource as? DexcomBLESource<G6Observer> else { return }
        await g6.setTransmitterID(
            entered: environment.glucoseSources.settings.g6TransmitterID, fromPump: pump.cgmHardwareInfo?.value)
    }

    /// The running Bluetooth CGM's session recording, for checks on a real sensor; `nil` for any other source.
    public func bluetoothCGMRecording() async -> String? {
        guard let recorder = backupSource as? any RecordsBluetoothSession else { return nil }
        return await recorder.sessionRecording()
    }

    /// Points the CGM test in settings at the running backup source, and at the reason when none runs.
    public func connect(_ test: CgmTestCoordinator) {
        test.probe = { [weak self] in
            guard let source = self?.backupSource else { return nil }
            return await .of(source)
        }
        test.nothingRunning = { [weak self] in
            guard let self, self.chosenBackupSourceID != nil else { return .noneSelected }
            return self.backupHeldOffUntil != nil ? .paused : .stopped
        }
    }
}

// MARK: - Remotes

/// A remote the phone answers: the watch, the Mac or the Apple Watch, each with a link and a host of its own.
struct ConnectedRemote {
    let peer: RemotePeer
    let link: WatchLink
    let host: RemoteHost
}

extension AppModel {
    /// A remote's dismiss results, kept beside the ledger; none without a data directory.
    func dismissResultStore(for peer: RemotePeer) -> FileDismissResultStore? {
        environment.dataDirectory.map { FileDismissResultStore(url: FileDismissResultStore.url(in: $0, for: peer)) }
    }

    /// A remote's last cancels' request IDs, kept beside the ledger; none without a data directory.
    func handledCancelStore(for peer: RemotePeer) -> FileHandledCancelStore? {
        environment.dataDirectory.map { FileHandledCancelStore(url: FileHandledCancelStore.url(in: $0, for: peer)) }
    }

    /// The dismiss results named the forgotten pump's alerts. A remote with no host running has its file emptied.
    func forgetDismissResults() async {
        for remote in remotes { await remote.host.forgetDismissResults() }
        for peer in RemotePeer.all where !remotes.contains(where: { $0.peer == peer }) {
            try? dismissResultStore(for: peer)?.save([])
        }
    }

    /// Tells the alerts how the watch's link stands as the task runs, not as it was started: two in a row can run
    /// in either order.
    private func tellWatchStuck() {
        Task { [weak self] in
            guard let self else { return }
            await alerts.watchStuckChanged(watch?.sendsStuck ?? false)
        }
    }

    func startRemotes(appActive: Bool) {
        for (peer, transport) in remoteTransports { start(peer, transport, appActive: appActive) }
    }

    private func start(_ peer: RemotePeer, _ transport: any WatchTransport, appActive: Bool) {
        let link = WatchLink(
            transport: transport, clock: environment.watchClock ?? SystemWatchLinkClock(),
            configuration: peer == .watch ? environment.watchLinkConfiguration : .init())
        let alertTime = environment.watchBackgroundTime.map(WatchAlertBackgroundTime.init)
        link.onChange = { [weak self] state in
            let wasStuck = self?.remoteLinks[peer]?.sendsStuck ?? false
            self?.noteRemote(peer, state, after: self?.remoteLinks[peer])
            self?.remoteLinks[peer] = state
            if peer == .watch, let self {
                diagnosticsHistory.take(state, now: now)
                if state.sendsStuck != wasStuck {
                    tellWatchStuck()
                    Task { await self.saveDiagnostics() }
                }
            }
            alertTime?.follow(
                state.alertsOnTheirWay(),
                connected: state.paired && state.device == .connected && state.appInstalled != false)
        }
        let services = SessionRemoteServices(
            session: session, ledger: ledger, alerts: alerts, peer: peer,
            backupGlucose: { [weak self] in await MainActor.run { self?.backup } },
            history: { [weak self] since in
                await MainActor.run { self?.glucoseHistory.filter { $0.date >= since } ?? [] }
            },
            historyBolus: { [weak self] in
                await MainActor.run { self.flatMap { LastBolus.newestRecord($0.bolusMarkers, now: $0.now) } }
            },
            reviewUnknown: { [weak self] in await self?.reviewUnknownOutcomes() },
            clearUnknown: { [weak self] review in await self?.clearUnknownOutcomesInApp(review) ?? false },
            clock: environment.clock)
        let host = RemoteHost(
            link: link, services: services, settings: remoteSettings(for: peer), peer: peer,
            dismissResults: dismissResultStore(for: peer), handledCancels: handledCancelStore(for: peer),
            clock: environment.clock)
        remotes.append(ConnectedRemote(peer: peer, link: link, host: host))
        link.start()
        link.submit(.appActive(appActive))
        remoteLinks[peer] = link.state
        Task { await host.start() }
    }
}

// MARK: - Display

extension AppModel {
    /// What the screens show for each pump value at `now`.
    public func pumpDisplay(now: Date) -> PumpDisplay {
        PumpDisplay(
            pump: display, freshness: freshness, unit: settings.glucoseUnit,
            showUnitLabels: settings.showGlucoseUnitLabels,
            lastAutoCorrection: lastAutoCorrection, historyBolus: LastBolus.newestRecord(bolusMarkers, now: now),
            now: now)
    }

    /// The name of the backup source supplying the glucose shown, while it does.
    public var failoverSourceName: String? {
        guard case .failover(let id, _) = glucoseProvenance else { return nil }
        return glucoseSources.descriptor(id: id)?.name
    }
}

// MARK: - Widgets and the Live Activity

extension AppModel {
    /// The snapshot the widgets and the Live Activity show, from what the app shows now.
    public var statusSnapshot: StatusSnapshot {
        let snapshot = StatusPublisher.snapshot(
            display: display, provenance: glucoseProvenance,
            sourceName: backupSourceID.flatMap { glucoseSources.descriptor(id: $0)?.name },
            history: glucoseHistory, lastAutoCorrection: lastAutoCorrection, settings: settings,
            freshness: freshness, paired: pairing != nil, alerts: alertSnapshot?.active ?? [], bolusBlock: bolusBlock,
            boluses: bolusMarkers, controlIQAutomated: controlIQAutomated, now: now)
        return carriedSnapshot.map { StatusPublisher.carrying($0, into: snapshot) } ?? snapshot
    }

    /// The readers outside the alert and dose paths (`PhoneStatusReader`).
    var statusReaders: [any PhoneStatusReader] { [hueLights] }

    /// What the readers are told: the glucose the dashboard shows and every condition the alert engine
    /// tracks, whatever the notification settings.
    var phoneStatus: PhoneStatus {
        PhoneStatus(
            glucose: display.glucose, freshness: freshness, conditions: alertSnapshot?.conditions ?? [], now: now)
    }

    /// Tells the status readers, saves the snapshot for the widgets (reloading them when what they show
    /// changed), and updates the Live Activity.
    func publishSurfaces(appActive: Bool? = nil) {
        guard started else { return }
        let status = phoneStatus
        for reader in statusReaders { reader.statusChanged(status) }
        let snapshot = statusSnapshot
        environment.statusStore.save(snapshot)
        if StatusPublisher.needsReload(snapshot, last: lastWidgetReload, now: now) {
            lastWidgetReload = (snapshot, now)
            environment.reloadWidgets()
        }
        publishControls()
        guard let liveActivity = environment.liveActivity else { return }
        if settings.liveActivityEnabled {
            let layout = settings.liveActivityLayout
            var plotted = snapshot
            plotted.recent = StatusPublisher.points(glucoseHistory, hours: layout.plotRangeHours, now: now)
            let flow = liveActivityFlow
            let content = LiveActivityContent.make(
                from: plotted, layout: layout, panel: flow.panel, alerts: flow.alertSummary, now: now)
            // Started whenever none is showing (iOS allows it only in the foreground); otherwise updated
            // on the widgets' rule, so routine pump reads don't flood ActivityKit with identical updates. One due to
            // be replaced or ended for its age doesn't wait for something to change.
            let active = appActive ?? sceneActive ?? false
            guard
                !liveActivity.isRunning || liveActivity.isDue(content, appActive: active)
                    || StatusPublisher.needsLiveActivityUpdate(content, last: lastLiveActivityUpdate, now: now)
            else { return }
            liveActivity.show(content, staleDate: content.staleDate(now: now), appActive: active)
            if liveActivity.isRunning { lastLiveActivityUpdate = (content, now) }
        } else if liveActivity.anyListed {
            // An ended card iOS still shows counts too: switching off takes it off the Lock Screen.
            liveActivity.end()
            lastLiveActivityUpdate = nil
        }
    }
}

// MARK: - Live Activity buttons

extension AppModel {
    /// The Live Activity's screens, made on first use.
    var liveActivityFlow: LiveActivityFlow {
        if let flow = liveActivityFlowStorage { return flow }
        let flow = LiveActivityFlow(model: self)
        liveActivityFlowStorage = flow
        return flow
    }

    /// Turns the Live Activity on or off from Shortcuts: the settings screen's own switch, so the screen,
    /// the model and the Live Activity follow it as they follow the switch. It touches only the setting and
    /// the Live Activity, never the pump, and leaves the Live Activity's bolus switch as it is.
    public func setLiveActivityEnabled(_ on: Bool) {
        settings.liveActivityEnabled = on
        // Applied now, not on the settings observer's next turn: a shortcut that runs in the background
        // gets the end to ActivityKit before iOS suspends the app. The observer's later pass finds nothing
        // left to do. During a launch (a shortcut that launched the app) nothing is loaded yet to show:
        // the launch's own last step applies the setting.
        if launched { publishSurfaces() }
    }

    /// A Live Activity button's tap, from its intent. Returns once its step is done.
    /// - Parameter unlocked: it came through the intent that needs an unlocked device.
    public func liveActivityTapped(_ tap: LiveActivityTap, unlocked: Bool) async {
        await liveActivityFlow.handle(tap, unlocked: unlocked)
        // The intent's `perform` returns when this does, and iOS may suspend the app then: the update it
        // published has to land first, or the card waits for the next wake.
        await environment.liveActivity?.flush()
    }
}

// MARK: - Diagnostics

extension AppModel {
    /// A text export for debugging on-device problems: both links' telemetry and transition logs, the
    /// pump's identity, the alerts and the ledger. No pairing code, password or glucose history.
    public func diagnostics() async -> String {
        var bundle = await diagnosticsBundle()
        bundle.earlierRuns = diagnosticsHistory.text
        bundle.events = events.text
        return bundle.text
    }

    /// Writes this run's diagnostics to the file the next runs' exports read.
    func saveDiagnostics() async {
        let details = await diagnosticsBundle().linkLines
        diagnosticsHistory.save(details: details, now: now)
    }

    private func diagnosticsBundle() async -> DiagnosticsBundle {
        let link = await session.linkState()
        return await DiagnosticsBundle(
            generatedAt: now, appVersion: Self.appVersion, pairing: pairing, pump: pump, link: link,
            linkNow: connection.now, watch: watch, watchNow: remotes.first { $0.peer == .watch }?.link.now ?? 0,
            appleWatch: remoteTransports.first { $0.peer == .appleWatch }?.transport.diagnostics ?? [],
            alerts: alertSnapshot, ledger: ledger.ledger,
            glucoseProvenance: glucoseProvenance, backupSourceID: backupSourceID, backup: backup,
            historySync: historySync, logbookCount: logbook.count)
    }

    public static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
