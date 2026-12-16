import Alerts
import Foundation
import MealDetection
import faBolusCore

/// What the missed-meal setting shows about the check: running, or why it can't.
public enum MissedMealState: Equatable, Sendable {
    /// The alert is off in the notification settings.
    case off
    /// Checking with each new reading.
    case watching
    /// The check can't run, and why. `retryable` when the pump's profile couldn't be read: the user may ask
    /// for it again.
    case waiting(MissedMealSkip)
}

extension MissedMealState {
    /// What the setting says about the check, in a line.
    public var text: String {
        switch self {
        case .off: return "Off"
        case .watching: return "Watching your glucose"
        case .waiting(let reason):
            switch reason {
            case .noProfile: return "Waiting for the pump’s profile"
            case .noCarbRatio: return "Needs a carb ratio in the pump’s profile"
            case .noInsulinSensitivity: return "Needs a correction factor in every segment of the pump’s profile"
            case .noScheduledBasal: return "Needs a basal rate in every segment of the pump’s profile"
            case .staleGlucose: return "Waiting for a current glucose reading"
            case .historyNotCurrent: return "Waiting for the pump’s history"
            case .basalHistoryIncomplete: return "Waiting for 8 hours of pump history"
            case .bolusInProgress: return "Paused while a bolus is delivered"
            case .bolusWithoutCarbs: return "Paused for 2 hours after a bolus without carbs"
            case .extendedBolus: return "Paused while an extended bolus is still acting"
            }
        }
    }

    /// The pump's profile couldn't be read: the setting offers to ask for it again.
    public var offersRetry: Bool { self == .waiting(.noProfile) }
}

/// The missed-meal alert: Loop's detector run on the pump's history and the stored glucose, Loop's
/// notification rules (its cooldown, its carb clamp), and the ways the alert is addressed. It never doses
/// and never fills a bolus by itself: Bolus opens the bolus screen, with the estimate in it only when the user
/// turned pre-fill on.
extension AppModel {
    /// How far back the check reads: Loop's lookback plus its insulin's action, for the doses still acting.
    static let missedMealHistorySpan: TimeInterval = 9 * 3600
    static let missedMealRecordKey = "missedMealLastNotification"

    /// Runs the check: after each history sync, each pump event that may change its answer, and every minute.
    /// Cheap when the alert is off.
    func checkMissedMeal() async {
        let policyOn = await alerts.policy.notifies(.missedMeal)
        guard policyOn else {
            missedMealState = .off
            return
        }
        // A person's bolus since the notice was posted addresses it, wherever it was given.
        if missedMealShowing != nil, missedMealBolusSinceNotice() {
            await missedMealAddressed(openBolus: false)
        }
        guard let historyStore else { return }
        let now = self.now
        let range = now.addingTimeInterval(-Self.missedMealHistorySpan)...now.addingTimeInterval(5 * 60)
        let inputs = MissedMealInputs(
            now: now, glucose: historyStore.sourcedGlucose(in: range), boluses: historyStore.pumpBoluses(in: range),
            deliveryChanges: historyStore.deliveryChanges(in: range), carbs: historyStore.carbs(in: range),
            profile: pump.profile?.value, historySyncedAt: lastHistorySyncedAt,
            bolusInProgress: pump.bolusState?.value.isInProgress == true, freshness: freshness)
        let detection: MissedMealDetection
        switch MissedMealCheck.evaluate(inputs) {
        case .skipped(let reason):
            missedMealState = .waiting(reason)
            return
        case .evaluated(let result):
            missedMealState = .watching
            detection = result
        }
        guard let profile = inputs.profile, let carbRatio = profile.segment(at: now)?.carbRatio,
            let maxBolus = pump.bolusCalculator?.value.maxBolusUnits
        else { return }
        guard
            let request = MissedMealNotificationPolicy.notification(
                at: now, for: detection.status, lastNotification: missedMealRecord, notificationsEnabled: true,
                currentCarbRatio: carbRatio, maxBolus: maxBolus, bolusTimeRemaining: nil)
        else { return }
        missedMealRecord = request.record
        let notice = MissedMealNotice(
            mealStart: request.mealStart, estimatedCarbs: request.clampedCarbAmount,
            fireDate: request.delay.map { now.addingTimeInterval($0) }, expiresAt: request.expirationDate)
        await alerts.missedMealChanged(notice)
    }

    /// Whether a person gave a bolus after the showing notice was posted, by the pump's history. Control-IQ's own
    /// corrections don't count: a missed meal drives glucose up, which is when Control-IQ corrects, and that
    /// would take the notice away before anyone saw it. The bolus status and LastBolusStatus can't tell who gave
    /// a bolus, so only the history decides, after its next sync.
    func missedMealBolusSinceNotice() -> Bool {
        guard let postedAt = missedMealRecord?.deliveryTime else { return false }
        let boluses = historyStore?.pumpBoluses(in: postedAt...now.addingTimeInterval(60)) ?? []
        return boluses.contains { $0.detail?.automatic != true }
    }

    /// The alert was addressed: Bolus or Dismiss on the phone's notification or the watch, a swipe on the phone,
    /// or a bolus delivered while it showed. It goes from both. Bolus opens the bolus screen, filled only when
    /// the user turned pre-fill on.
    public func missedMealAddressed(openBolus: Bool) async {
        let notice = missedMealShowing
        await alerts.missedMealChanged(nil)
        guard openBolus else { return }
        bolusPrefill = missedMealPrefill(for: notice)
        bolusPrefillUntil = notice?.expiresAt
        openBolusRequested = true
    }

    /// The pre-fill for the bolus screen, taken once: nil once its notice has expired, so a screen that couldn't
    /// open then (read-only, a pump that can't bolus) never fills an old estimate later.
    public func takeBolusPrefill() -> BolusPrefill? {
        defer {
            bolusPrefill = nil
            bolusPrefillUntil = nil
        }
        guard let prefill = bolusPrefill, let until = bolusPrefillUntil, until > now else { return nil }
        return prefill
    }

    /// The estimate as a bolus entry starts with it, for the phone's screen and the watch's: only with pre-fill
    /// turned on and a notice still current. Grams with carb entry on, else units over the pump's carb ratio.
    func missedMealPrefill(for notice: MissedMealNotice?) -> BolusPrefill? {
        guard settings.missedMealPrefill, let notice, notice.expiresAt > now, notice.estimatedCarbs > 0 else {
            return nil
        }
        if !screenCarbsOff {
            // Whole grams, as the screens dial them; odd in Tia mode, so the entry starts as one it can dose.
            let grams = Int(notice.estimatedCarbs.rounded())
            return .carbs(grams: Double(settings.oddCarbs?.apply(grams) ?? grams))
        }
        guard let ratio = pump.profile?.value.segment(at: now)?.carbRatio, ratio > 0 else { return nil }
        return .foodUnits(notice.estimatedCarbs / ratio)
    }

    /// The notice showing, as the alert pipeline holds it (it survives a relaunch there).
    var missedMealShowing: MissedMealNotice? { alertSnapshot?.missedMeal }

    /// The missed-meal setting's "Try again": the pump's profile is asked for again, whatever stopped it.
    public func retryMissedMealProfile() async {
        await session.retryProfileRead()
    }

    /// Loop's record of the last notice, for its cooldown, kept across launches as Loop keeps it.
    var missedMealRecord: MissedMealNotification? {
        get {
            environment.settingsDefaults.data(forKey: Self.missedMealRecordKey)
                .flatMap { try? JSONDecoder().decode(MissedMealNotification.self, from: $0) }
        }
        set {
            let data = newValue.flatMap { try? JSONEncoder().encode($0) }
            environment.settingsDefaults.set(data, forKey: Self.missedMealRecordKey)
        }
    }
}

extension PumpBolusState {
    var isInProgress: Bool {
        if case .inProgress = self { return true }
        return false
    }
}
