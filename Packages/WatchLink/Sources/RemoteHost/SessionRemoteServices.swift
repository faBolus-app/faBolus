import Alerts
import Foundation
import PumpSession
import RemoteProtocol
import faBolusCore

/// The host's services from the app's own parts: the pump session, the ledger and the alert pipeline,
/// plus the backup CGM source and the glucose history, which the app owns.
public struct SessionRemoteServices: RemoteHostServices {
    /// The watch's Bolus or Dismiss on the missed-meal alert: addressed, so it goes from the phone and the
    /// watch. The watch opens its own bolus entry for Bolus; the phone's screen stays as it is. Its Acknowledge
    /// stops an alert's repeat and alarm, as the phone's does.
    public func alertActionTaken(_ alert: ActiveAlert, action: AlertActionToken) async {
        switch action {
        case .acknowledge:
            await alerts.acknowledge(alert.identifier)
        case .bolus, .dismiss:
            guard alert.category == .missedMeal else { return }
            await alerts.missedMealChanged(nil)
        }
    }

    /// A deliberate action on the watch: UserInteraction to a pump that tracks one, never acknowledging its
    /// Auto-Off alert (`PumpSession.remoteUserInteraction`).
    public func userInteraction() async { await session.remoteUserInteraction() }

    let session: PumpSession
    let ledger: DurableBolusLedger
    let alerts: AlertCoordinator
    let peerId: String
    let backupGlucose: @Sendable () async -> GlucoseSourceState?
    let history: @Sendable (Date) async -> [faBolusCore.GlucoseReading]
    let historyBolus: @Sendable () async -> RecordedBolus?
    let reviewUnknown: @Sendable () async -> UnknownOutcomeReview?
    let clearUnknown: @Sendable (UnknownOutcomeReview) async -> Bool
    let clock: @Sendable () -> Date

    /// - Parameters:
    ///   - backupGlucose: the selected backup source's state, or `nil` when there is none.
    ///   - history: glucose since a time, oldest first (the app's `GlucoseHistoryStore`).
    ///   - historyBolus: the newest bolus of the pump's history the app holds.
    ///   - reviewUnknown, clearUnknown: the app's review of the unknown outcomes on a pump with no screen, and
    ///     its clear (`AppModel.reviewUnknownOutcomes`, `clearUnknownOutcomesInApp`), so the watch reviews and
    ///     clears by the same rules as the phone's banner. Without them the watch can't clear.
    public init(
        session: PumpSession, ledger: DurableBolusLedger, alerts: AlertCoordinator, peerId: String = "garmin",
        backupGlucose: @escaping @Sendable () async -> GlucoseSourceState?,
        history: @escaping @Sendable (Date) async -> [faBolusCore.GlucoseReading],
        historyBolus: @escaping @Sendable () async -> RecordedBolus? = { nil },
        reviewUnknown: @escaping @Sendable () async -> UnknownOutcomeReview? = { nil },
        clearUnknown: @escaping @Sendable (UnknownOutcomeReview) async -> Bool = { _ in false },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.reviewUnknown = reviewUnknown
        self.clearUnknown = clearUnknown
        self.session = session
        self.ledger = ledger
        self.alerts = alerts
        self.peerId = peerId
        self.backupGlucose = backupGlucose
        self.history = history
        self.historyBolus = historyBolus
        self.clock = clock
    }

    public func pump() async -> (PumpState, GlucoseProvenance) {
        await merge(await session.state, freshness: await session.freshness)
    }

    public func bolusBlock() async -> BolusBlock? { await ledger.block }

    public func ledgerEntry(_ key: RemoteBolusLedger.Key) async -> RemoteBolusLedger.Entry? {
        await ledger.ledger.entry(key)
    }

    public func compose(
        _ request: RemoteDoseRequest, access: AccessPolicy.AccessContext, remoteSizeLimitUnits: Double?,
        oddCarbs: OddCarbs?
    ) async -> RemoteDoseDecision {
        let preparation = await session.prepareDose()
        let (pump, _) = await merge(preparation.pump, freshness: preparation.freshness)
        return DoseComposer.composeRemote(
            request, ledger: preparation.ledger,
            context: preparation.context(
                pump: pump, access: access, remoteSizeLimitUnits: remoteSizeLimitUnits, oddCarbs: oddCarbs))
    }

    public func deliver(_ dose: ComposedDose) async -> DeliveryResult { await session.deliver(dose) }

    public func cancelBolus(onlyIf expected: Int?) async -> (result: CancelResult, bolusId: Int?) {
        await session.cancelBolus(onlyIf: expected)
    }
    public func cancelBolus(for key: RemoteBolusLedger.Key) async -> (result: CancelResult, bolusId: Int?) {
        await session.cancelBolus(for: key)
    }

    public func dismiss(_ alert: PumpAlert) async -> DismissOutcome { await session.dismiss(alert) }

    public func refreshGlucose() async { await session.refreshGlucose() }

    public func glucoseHistory(since: Date) async -> [faBolusCore.GlucoseReading] { await history(since) }

    /// From the logbook the session keeps (newest first), which is saved with the history store and
    /// reloaded at launch. With none in it, the answer is "none known", never a wrong time.
    public func lastAutoCorrection() async -> Date? {
        await session.historyEvents.first { $0.category == .autoCorrection }?.date
    }

    public func lastHistoryBolus() async -> RecordedBolus? { await historyBolus() }

    /// The newest bolus in flight that is an extended one.
    public func extendedInFlight() async -> RemoteBolusLedger.Entry? {
        await ledger.ledger.allEntries.last {
            guard $0.outcome.isInFlight, case .extended = $0.request.shape else { return false }
            return true
        }
    }

    public func extendedBolusMayBeRunning() async -> Bool { await session.extendedBolusMayBeRunning() }

    public func reviewUnknownOutcomes() async -> UnknownOutcomeReview? { await reviewUnknown() }

    public func clearUnknownOutcomes(_ review: UnknownOutcomeReview) async -> Bool { await clearUnknown(review) }

    public func ledgerRefusal(_ key: RemoteBolusLedger.Key) async -> RemoteBolusLedger.RemoteRefusal? {
        await ledger.ledger.remoteRefusal(key)
    }

    /// A failed save keeps it in memory, where this process still refuses a resend, and it goes with the
    /// ledger's next save. It doesn't block new boluses (the ledger's rule): a refusal never does.
    public func recordRefusal(
        _ key: RemoteBolusLedger.Key, reason: String, confirmations: [DoseConfirmation.Kind]
    ) async {
        _ = try? await ledger.recordRemoteRefusal(key, reason: reason, confirmations: confirmations, now: clock())
    }

    public func remoteBolusRefused(requestId: String, reason: String) async {
        await alerts.remoteBolusRefused(peerId: peerId, requestId: requestId, reason: reason)
    }

    private func merge(_ state: PumpState, freshness: FreshnessThresholds) async -> (PumpState, GlucoseProvenance) {
        let (merged, _, provenance) = GlucoseArbiter.merge(
            pumpState: state, pumpHistory: [], source: await backupGlucose(), thresholds: freshness, now: clock())
        return (merged, provenance)
    }
}
