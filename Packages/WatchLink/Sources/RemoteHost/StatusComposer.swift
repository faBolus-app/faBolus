import Alerts
import CryptoKit
import Foundation
import RemoteProtocol
import faBolusCore

/// Everything a status is built from, captured at one moment.
public struct StatusInputs: Sendable {
    /// With glucose already merged from any backup source (`GlucoseArbiter.merge`).
    public var pump: PumpState
    public var glucoseProvenance: GlucoseProvenance
    public var access: AccessPolicy.AccessContext
    public var bolusBlock: BolusBlock?
    /// The alerts the phone holds and has announced (`AlertSnapshot.active`).
    public var alerts: [ActiveAlert]
    /// What the missed-meal alert's Bolus starts the watch's bolus entry with; nil is an empty entry.
    public var missedMealPrefill: BolusPrefill?
    /// When Control-IQ last gave an automatic correction, from the pump's history; `nil` when none is known.
    public var lastAutoCorrection: Date?
    /// The newest bolus of the pump's history the phone holds; the Last bolus is the newer of it and the
    /// pump's status (`LastBolus`).
    public var historyBolus: RecordedBolus?
    public var configRevision: String
    public var remoteSizeLimitUnits: Double?
    public var now: Date
    /// The extended bolus in flight, from the ledger: the status shows it, its later part too, which the
    /// pump's bolus status no longer names.
    public var extendedInFlight: RemoteBolusLedger.Entry?
    /// The watch app said in its last poll that it handles a pump with no screen of its own. Without it such a
    /// pump shows `remoteBolusNotOffered`, as the composer refuses its requests.
    public var watchHandlesNoScreenPump: Bool
    /// The phone's freshness windows (`PumpSession.freshness`), so what the status says a dose may use is what
    /// the phone's composer would take.
    public var freshness: FreshnessThresholds
    /// The remote the status is for: whether it may bolus is judged by its own switch.
    public var surface: AccessPolicy.Surface

    public init(
        pump: PumpState, glucoseProvenance: GlucoseProvenance, access: AccessPolicy.AccessContext,
        bolusBlock: BolusBlock?, alerts: [ActiveAlert], lastAutoCorrection: Date?, historyBolus: RecordedBolus? = nil,
        configRevision: String, remoteSizeLimitUnits: Double?, now: Date, missedMealPrefill: BolusPrefill? = nil,
        extendedInFlight: RemoteBolusLedger.Entry? = nil, watchHandlesNoScreenPump: Bool = false,
        freshness: FreshnessThresholds = .standard, surface: AccessPolicy.Surface = .garmin
    ) {
        self.surface = surface
        self.freshness = freshness
        self.watchHandlesNoScreenPump = watchHandlesNoScreenPump
        self.extendedInFlight = extendedInFlight
        self.missedMealPrefill = missedMealPrefill
        self.pump = pump
        self.glucoseProvenance = glucoseProvenance
        self.access = access
        self.bolusBlock = bolusBlock
        self.alerts = alerts
        self.lastAutoCorrection = lastAutoCorrection
        self.historyBolus = historyBolus
        self.configRevision = configRevision
        self.remoteSizeLimitUnits = remoteSizeLimitUnits
        self.now = now
    }
}

/// Builds the status the watch is sent. Each value keeps the time it was measured, so the watch judges its
/// age itself; a value whose time can't be trusted isn't sent, rather than sent as current. A value outside
/// what the message allows isn't sent either: one bad reading must not make every status unreadable.
public enum StatusComposer {
    /// The pump's reason its reading shouldn't correct a dose by itself, as the phone's composer checks it:
    /// the remote then doses carbs only, with no question, as the phone does.
    static func cautionToken(_ caution: PumpGlucoseCaution) -> GlucoseCautionToken {
        switch caution {
        case .outOfRange(.low): return .low
        case .outOfRange(.high): return .high
        case .sensorState: return .sensor
        case .checkBG: return .checkBG
        case .autoFillOff: return .autoFillOff
        case .cgmStateNotRead: return .notRead
        }
    }

    /// The caution the status's reading carries. Besides the pump's own: the status shows the pump's latest
    /// CGM reading, but the phone corrects from the one its calculator reply carries
    /// (`PumpState.correctionReading`). While that one is missing or past the glucose window the phone
    /// corrects nothing from a current reading, so the watch is told the reading can't be checked and doses
    /// carbs only, rather than offer a correction the phone would drop. A stale reading the user may still
    /// include stays offered while it is the same reading the phone would include. A reading from another
    /// glucose source is its own correction reading, judged as before.
    static func caution(_ inputs: StatusInputs) -> GlucoseCautionToken? {
        let pump = inputs.pump
        if let caution = pump.glucoseCaution() { return cautionToken(caution) }
        guard let shown = pump.glucose, shown.source == .pump else { return nil }
        let window = inputs.freshness.glucoseStaleAfter
        guard let corrects = pump.correctionReading else { return .notRead }
        if corrects.valueIfFresh(within: window, now: inputs.now) != nil { return nil }
        // The same reading, not only the same number: the phone judges including it from its own time.
        let shownStale = shown.valueIfFresh(within: window, now: inputs.now) == nil
        let sameReading =
            corrects.value.mgdl == shown.value.mgdl
            && abs(corrects.measuredAt.timeIntervalSince(shown.measuredAt)) <= PumpState.sameReadingSlack
        return shownStale && sameReading ? nil : .notRead
    }

    public static func compose(_ inputs: StatusInputs) -> StatusPayload {
        let pump = inputs.pump
        let now = inputs.now
        func at<V>(_ o: Observed<V>?) -> Int? {
            guard let o, o.hasValidTime, o.measuredAt <= now.addingTimeInterval(Observed<V>.futureSkewTolerance)
            else { return nil }
            // The time the phone ages it from, so the watch never shows it current longer than the phone.
            return epoch(o.agedFrom)
        }
        let glucose = pump.glucose.flatMap { g -> Timed<RemoteProtocol.GlucoseReading>? in
            guard WireLimits.glucose.contains(g.value.mgdl) else { return nil }
            return at(g).map {
                Timed(
                    GlucoseReading(
                        mgdl: g.value.mgdl, trend: g.value.trend.flatMap(trendToken),
                        backup: inputs.glucoseProvenance.isFailover,
                        caution: caution(inputs)), at: $0)
            }
        }
        let iob = pump.insulinOnBoard.flatMap { o in at(o).flatMap { t in milliunits(o.value).map { Timed($0, at: t) } }
        }
        // The units the phone's dashboard shows: none while the gauge read with the level says the cartridge is
        // empty. The watch ages the level itself, so the gauge goes with it past its window.
        let lowFrom = pump.capabilities.readPlan.cartridgeLow
        let reservoir = pump.reservoirUnits.flatMap { o in
            at(o).flatMap { t in
                milliunits(CartridgeShown.levelAsRead(o, gauge: pump.cartridgeGauge, lowFrom: lowFrom)).map {
                    Timed($0, at: t)
                }
            }
        }
        // Drawing only, and low by the phone's own rule, so the watch works out neither from the units.
        let cartridgeLow = pump.cartridgeShown(within: inputs.freshness.pumpStatusStaleAfter, now: now).isLow
        let battery = pump.battery.flatMap { o -> Timed<BatteryReading>? in
            guard (0...100).contains(o.value.percent) else { return nil }
            return at(o).map { Timed(BatteryReading(percent: o.value.percent, charging: o.value.isCharging), at: $0) }
        }
        let basal = pump.basalDeliveryState.flatMap { o -> Timed<BasalReading>? in
            guard let t = at(o) else { return nil }
            switch o.value {
            case .suspended: return Timed(.suspended, at: t)
            case .active(let rate): return milliunits(rate).map { Timed(.active(milliunitsPerHour: $0), at: t) }
            case .tempRate(let rate, let percent):
                let wirePercent = percent.flatMap { WireLimits.tempPercent.contains($0) ? $0 : nil }
                return milliunits(rate).map { Timed(.tempRate(milliunitsPerHour: $0, percent: wirePercent), at: t) }
            // Not sent as suspended, which says a bolus can't go: Basal-IQ stops basal only.
            case .basalIQSuspended: return Timed(.basalIQSuspended, at: t)
            }
        }
        // The newer of the pump's status and its history, so a bolus given on the pump's own screen shows once
        // its history is synced.
        let status = pump.lastBolus.flatMap { at($0) != nil ? $0.value : nil }
        let history = inputs.historyBolus.flatMap { $0.isRecorded(asOf: now) ? $0 : nil }
        let lastBolus = LastBolus.newest(status: status, history: history).flatMap { b -> Timed<Int>? in
            guard let t = epoch(b.at) else { return nil }
            return milliunits(b.units).map { Timed($0, at: t) }
        }
        let calculator = pump.bolusCalculator.flatMap { o -> Timed<CalculatorSettings>? in
            // With carbs off the ratio isn't used, and what the pump reports for it then isn't known: 0.
            guard let t = at(o), o.value.isUsable, let max = milliunits(o.value.maxBolusUnits),
                let ratio = o.value.carbsOff ? 0 : milliunits(o.value.carbRatio),
                WireLimits.carbRatioMilligrams.contains(ratio),
                WireLimits.calculatorMgdl.contains(o.value.correctionFactor),
                WireLimits.calculatorMgdl.contains(o.value.targetMgdl)
            else { return nil }
            return Timed(
                CalculatorSettings(
                    carbRatioMilligramsPerUnit: ratio, correctionFactor: o.value.correctionFactor,
                    targetMgdl: o.value.targetMgdl, maxBolusMilliunits: max, carbsOff: o.value.carbsOff), at: t)
        }
        let controlIQ = pump.controlIQ.flatMap { o in
            at(o).map {
                Timed(ControlIQReading(enabled: o.value.isEnabled, activity: activityToken(o.value.activity)), at: $0)
            }
        }
        let maxBasal = pump.maxBasalUnitsPerHour.flatMap { o in
            at(o).flatMap { t in milliunits(o.value).map { Timed($0, at: t) } }
        }
        // The session's times only while the pump says a session runs, as the phone's Details card shows them.
        // Its end is a read of its own, left out once it isn't current, so an old one never ages the times. The two go
        // with the older one's time, so neither looks newer than it is.
        var cgmSession: Timed<CGMSessionTimes>?
        if pump.cgmSessionActive?.value == true {
            let times = pump.cgmSessionTimes.flatMap { o in at(o).map { (o.value, $0) } }
            let current = pump.cgmSession?.valueIfFresh(within: inputs.freshness.settingsStatusStaleAfter, now: now)
            let end =
                current == nil
                ? nil : pump.cgmSessionEnd.flatMap(epoch).flatMap { end in at(pump.cgmSession).map { (end, $0) } }
            if let read = [times?.1, end?.1].compactMap({ $0 }).min() {
                cgmSession = Timed(
                    CGMSessionTimes(
                        startedAt: times?.0.sensorStarted.flatMap(epoch),
                        lastCalibrationAt: times?.0.lastCalibration.flatMap(epoch), endsAt: end?.0), at: read)
            }
        }
        var active: ActiveBolus?
        if case .inProgress(let entry)? = pump.bolusState?.value, let requested = milliunits(entry.programmedUnits),
            let started = epoch(entry.startDate)
        {
            active = ActiveBolus(
                requestedMilliunits: requested, deliveredMilliunits: entry.deliveredUnits.flatMap(milliunits),
                startedAt: started)
        }
        var running: DoseEntry?
        if case .inProgress(let entry)? = pump.bolusState?.value { running = entry }
        var laterPart: LaterPart?
        if let extended = extendedBolus(inputs.extendedInFlight, running: running) {
            // Another bolus running beside the later part is `active`, which a Cancel stops first; the later
            // part goes beside it, so the remote still shows it and keeps its Cancel.
            if let other = active, running?.syncIdentifier != inputs.extendedInFlight?.bolusId.map({ "\($0)" }),
                let ext = extended.extended
            {
                laterPart = LaterPart(
                    laterMilliunits: ext.laterMilliunits, durationSeconds: ext.durationSeconds,
                    startedAt: extended.startedAt)
                active = other
            } else {
                active = extended
            }
        }
        let autoCorrection = inputs.lastAutoCorrection.flatMap {
            $0 <= now.addingTimeInterval(CalcInputFreshness.futureSkewTolerance) ? epoch($0) : nil
        }
        let refusal = DoseComposer.availability(
            surface: inputs.surface, pump: pump, access: inputs.access, bolusBlock: inputs.bolusBlock,
            insulinStopped: pump.reportsInsulinStopped(within: inputs.freshness.pumpStatusStaleAfter, now: now),
            watchHandlesNoScreenPump: inputs.watchHandlesNoScreenPump)
        return StatusPayload(
            sentAt: wireEpoch(now), configRevision: inputs.configRevision, pumpLink: linkToken(pump.link),
            glucose: glucose, insulinOnBoardMilliunits: iob, reservoirMilliunits: reservoir, battery: battery,
            basal: basal, lastBolusMilliunits: lastBolus, calculator: calculator, controlIQ: controlIQ,
            maxBasalMilliunitsPerHour: maxBasal, cgmSession: cgmSession, lastAutoCorrectionAt: autoCorrection,
            bolusBlock: refusal.map(blockToken), activeBolus: active,
            alerts: alertItems(inputs.alerts, missedMealPrefill: inputs.missedMealPrefill),
            remoteLimitMilliunits: inputs.remoteSizeLimitUnits.flatMap(milliunits),
            extendedOffer: extendedOffer(
                pump: pump, access: inputs.access, surface: inputs.surface, running: inputs.extendedInFlight != nil),
            unknownReviewable: unknownReviewable(refusal, pump: pump),
            noPumpScreen: pump.capabilities.controls == .phoneIsDisplay, laterPart: laterPart,
            reservoirFullMilliunits: reservoir == nil
                ? nil : pump.capabilities.cartridgeFullScaleUnits.flatMap(milliunits).flatMap { $0 > 0 ? $0 : nil },
            reservoirLow: reservoir != nil && cartridgeLow)
    }

    /// The extended bolus in flight as the status shows it: every unit asked for, and its later part. While
    /// its now part runs the pump's bolus status gives its progress and start; after, the bolus is still going
    /// (for hours) though that status no longer names it, so its start is when the ledger saw it delivering.
    static func extendedBolus(_ entry: RemoteBolusLedger.Entry?, running: DoseEntry?) -> ActiveBolus? {
        guard let entry, entry.outcome == .delivering,
            case .extended(_, let laterUnits, let duration) = entry.request.shape,
            let total = milliunits(entry.request.totalUnits), let later = milliunits(laterUnits),
            duration.isFinite, WireLimits.extendedSeconds.contains(Int(duration))
        else { return nil }
        // The pump's bolus status says this bolus's progress only while it names it: another bolus running is
        // that one's, never this one's.
        let nowPart = running.flatMap { bolus in
            entry.bolusId.map { "\($0)" } == bolus.syncIdentifier ? bolus : nil
        }
        guard let started = nowPart.flatMap({ epoch($0.startDate) }) ?? epoch(entry.updatedAt) else { return nil }
        return ActiveBolus(
            requestedMilliunits: total, deliveredMilliunits: nowPart?.deliveredUnits.flatMap(milliunits),
            startedAt: started, extended: ExtendedPart(laterMilliunits: later, durationSeconds: Int(duration)))
    }

    /// What the watch may offer of an extended bolus: offered only where the phone would deliver one from it, so
    /// not while one is being delivered (`running`); a bolus all now may still go beside its later part.
    static func extendedOffer(
        pump: PumpState, access: AccessPolicy.AccessContext, surface: AccessPolicy.Surface = .garmin,
        running: Bool = false
    ) -> ExtendedBolusOffer? {
        guard
            let offer = DoseComposer.remoteExtendedOffer(
                surface: surface, pump: pump, access: access, extendedBolusRunning: running),
            offer.longest.isFinite, WireLimits.extendedSeconds.contains(Int(offer.longest)),
            let step = milliunits(offer.step), step > 0
        else { return nil }
        return ExtendedBolusOffer(longestSeconds: Int(offer.longest), stepMilliunits: step)
    }

    /// Whether the watch may review the unknown outcome blocking a bolus and clear its block: only on a pump
    /// whose block is cleared in an app (no screen to check), and only when that block is what stops a bolus
    /// from the watch, so a read-only or disabled watch never clears it.
    static func unknownReviewable(_ refusal: DoseRefusal?, pump: PumpState) -> Bool {
        guard case .blocked(.unknownOutcome)? = refusal else { return false }
        return pump.capabilities.unknownOutcome == .pumpRecordsThenClearInApp
    }

    /// The alerts the watch mirrors, most severe first, as many as a message carries. One the user turned
    /// off on the phone isn't in the list at all, nor is the one saying the watch gets nothing: it could only arrive
    /// once that's over.
    static func alertItems(_ alerts: [ActiveAlert], missedMealPrefill: BolusPrefill? = nil) -> [AlertItem] {
        let items = alerts.filter { $0.category != .watchStuck }.compactMap { alert -> AlertItem? in
            let intent: WatchIntentToken
            switch alert.watchIntent {
            case .off: return nil
            case .quiet: intent = .quiet
            case .alert, .urgent: intent = .alert
            }
            // The watch clears only what's `.available`: a pump not yet known is the phone's to try.
            let dismissable = alert.pumpAlert?.remoteClearOffered ?? false
            let missedMeal = alert.category == .missedMeal
            var prefillCarbs: Int?
            var prefillFood: Int?
            if missedMeal {
                switch missedMealPrefill {
                case .carbs(let grams): prefillCarbs = min(Int(grams.rounded()), WireLimits.maxCarbsGrams)
                case .foodUnits(let units): prefillFood = min(Int((units * 1000).rounded()), WireLimits.maxMilliunits)
                // A calibration's fingerstick is the phone's alone, never a missed meal's.
                case .glucose, nil: break
                }
            }
            return AlertItem(
                id: wireId(alert.identifier),
                title: truncated(alert.title, WireLimits.maxTitleLength),
                body: truncated(alert.watchBody ?? alert.body, WireLimits.maxTextLength),
                severity: severityToken(alert.severity),
                intent: intent, dismissable: dismissable, actions: actions(for: alert),
                prefillCarbs: prefillCarbs, prefillFoodMilliunits: prefillFood)
        }
        let ranked = items.enumerated().sorted {
            let a = rank($0.element.severity)
            let b = rank($1.element.severity)
            return a != b ? a > b : $0.offset < $1.offset
        }
        return Array(ranked.map(\.element).prefix(WireLimits.maxListCount))
    }

    /// What the watch may offer on `alert`, answered with `alertAction`. The missed-meal alert is answered on
    /// the watch as on the phone (every prompt can be answered from the watch): Bolus opens the watch's own
    /// bolus entry, Dismiss sets it aside. An alert repeating until acknowledged offers Acknowledge, and the
    /// watch's card for it closes only by its button: Clear on pump where the watch may clear it (which
    /// acknowledges it too), else Acknowledge.
    static func actions(for alert: ActiveAlert) -> [AlertActionToken] {
        if alert.category == .missedMeal { return [.bolus, .dismiss] }
        if alert.repeatsUntilAcknowledged { return [.acknowledge] }
        return []
    }

    /// An alert's ID on the wire: the phone's identifier when it fits, else a prefix and a digest of the
    /// whole, so two long identifiers never become one. A dismiss is matched the same way.
    static func wireId(_ identifier: String) -> String {
        guard identifier.count > WireLimits.maxIdLength else { return identifier }
        let digest = SHA256.hash(data: Data(identifier.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return String(identifier.prefix(WireLimits.maxIdLength - 17)) + "#" + digest
    }

    static func blockToken(_ refusal: DoseRefusal) -> BolusBlockToken {
        switch refusal {
        case .unavailable(let reason):
            switch reason {
            case .pumpNotLinked, .remoteUnreachable: return .pumpNotConnected
            case .bolusInFlight: return .bolusInProgress
            case .noCartridge: return .cartridgeNotReady
            case .accessDenied(.remotesReadOnly), .accessDenied(.phoneReadOnly): return .readOnly
            case .accessDenied(.remoteBolusDisabled): return .watchBolusOff
            case .accessDenied(.remoteBolusNotOffered): return .remoteBolusNotOffered
            // A refusal the protocol has no token for says so with the nearest one. A new token would be worse: a watch
            // or Mac app from before it drops the whole status message.
            case .insulinStopped, .accessDenied(.capabilityUnavailable), .accessDenied(.phoneOnly), .belowMinimum,
                .aboveMax:
                return .pumpCannotBolus
            }
        case .blocked(let block):
            switch block {
            case .bolusInProgress: return .bolusInProgress
            case .unknownOutcome: return .outcomeUnknown
            // Until the pump is read, as while it isn't connected: a moment.
            case .recordsNotRead: return .pumpNotConnected
            case .noDurableStore, .ledgerUnreadable, .outcomeNotSaved: return .deliveryLocked
            }
        default:
            return .pumpCannotBolus
        }
    }

    static func linkToken(_ link: PumpLinkState) -> PumpLinkToken {
        switch link {
        case .disconnected: return .disconnected
        case .scanning: return .scanning
        case .connecting: return .connecting
        case .authenticating: return .authenticating
        case .connected: return .connected
        }
    }

    static func trendToken(_ trend: GlucoseTrend) -> TrendToken? { TrendToken(rawValue: trend.token) }

    static func activityToken(_ activity: ControlIQActivity) -> ActivityToken {
        switch activity {
        case .normal: return .normal
        case .sleep: return .sleep
        case .exercise: return .exercise
        }
    }

    static func severityToken(_ severity: AlertSeverity) -> SeverityToken {
        switch severity {
        case .info: return .info
        case .warning: return .warning
        case .critical: return .critical
        }
    }

    private static func rank(_ s: SeverityToken) -> Int {
        switch s {
        case .info: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }
}

/// Units to milliunits, for the wire. `nil` for a value that isn't a finite amount in range.
func milliunits(_ units: Double) -> Int? {
    guard units.isFinite else { return nil }
    let mU = (units * 1000).rounded()
    guard mU >= 0, mU <= Double(WireLimits.maxMilliunits) else { return nil }
    return Int(mU)
}

/// Now in epoch seconds for a message's `sentAt`, held to what the watch can store: a phone whose clock is
/// that far off still sends messages that read.
func wireEpoch(_ date: Date) -> Int {
    let s = date.timeIntervalSince1970
    guard s.isFinite else { return WireLimits.epochs.lowerBound }
    return Int(min(Double(WireLimits.epochs.upperBound), max(Double(WireLimits.epochs.lowerBound), s.rounded(.down))))
}

/// Epoch seconds the watch can hold, or `nil`.
func epoch(_ date: Date) -> Int? {
    let s = date.timeIntervalSince1970
    guard s.isFinite, s >= 1_577_836_800, s <= 2_147_483_647 else { return nil }
    return Int(s.rounded(.down))
}

func truncated(_ s: String, _ limit: Int) -> String {
    guard s.count > limit else { return s }
    return String(s.prefix(limit - 1)) + "…"
}
