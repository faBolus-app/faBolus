import Foundation
import faBolusCore

/// What the engine reads from the bolus ledger at one moment.
public struct LedgerView: Sendable, Hashable {
    public var entries: [RemoteBolusLedger.Entry]
    /// The ledger file can't be read, so it may be hiding an unknown outcome.
    public var unreadable: Bool
    /// The entries are everything there is: false when the ledger can't be read or has no store, so an
    /// empty ledger says nothing about the boluses being followed.
    public var isComplete: Bool

    public init(entries: [RemoteBolusLedger.Entry], unreadable: Bool, isComplete: Bool? = nil) {
        self.entries = entries
        self.unreadable = unreadable
        self.isComplete = isComplete ?? !unreadable
    }

    public init(_ ledger: RemoteBolusLedger, block: BolusBlock?) {
        self.init(
            entries: ledger.allEntries, unreadable: block == .ledgerUnreadable,
            isComplete: block != .ledgerUnreadable && block != .noDurableStore)
    }
}

/// Everything that can change which notifications should be showing.
public enum AlertInput: Sendable {
    /// The app process started. Comes first, with the ledger as it loaded and whether a pump is paired:
    /// a paired pump that this process hasn't reached yet is down until it connects.
    case launched(LedgerView, pumpPaired: Bool)
    /// The user forgot the pump: nothing about it is alerted any more.
    case unpaired
    /// An event from the pump session.
    case pump(PumpEvent)
    /// The ledger changed outside a session event (the user confirmed an outcome on the pump).
    case ledger(LedgerView)
    /// The glucose conditions, judged by the caller from measurement times.
    case glucose(urgentLow: Bool, cgmLost: Bool)
    /// The user changed the alert settings.
    case policy(AlertPolicy)
    /// The phone refused a remote's bolus request before it reached the pump.
    case remoteBolusRefused(peerId: String, requestId: String, reason: String)
    /// A clear the user asked for from a pump alert's notification didn't clear it (the pump wasn't
    /// reachable in time, or didn't act on it): they're told to clear it on the pump.
    case pumpClearFailed(PumpAlert)
    /// Time passed; nothing else changed.
    case tick
    /// The missed-meal check found a meal to announce (Loop's detector and its notification rules), or the one
    /// showing was addressed: nil withdraws it from the phone and the watch.
    case missedMeal(MissedMealNotice?)
    /// Notifications are allowed again after being off: post again what the OS refused meanwhile.
    case notificationsAllowed
    /// What the bedtime check holds now (`BedtimePlanner.notice`), or nothing.
    case bedtime(BedtimeNotice?)
    /// faBolus's quiet mode turned on or off (a Focus asking for it, or the user's switch), and when it ends by
    /// itself, if it does.
    case quiet(Bool, until: Date? = nil)
    /// The user acknowledged the alert with this identifier (a tap or swipe on its notification, Stop on its
    /// alarm, or Acknowledge in the app): it stops repeating and its alarm stops. Its notification stays
    /// while the condition holds.
    case acknowledged(String)
    /// The most the paired pump lets alerts escalate (`PumpCapabilities.maxAlertEscalation`).
    case escalationCeiling(AlertEscalation)
    /// The alarm channels iOS allows changed.
    case alarmAvailability(AlarmAvailability)
    /// faBolus couldn't start or stop Exercise or Sleep for a Focus. Each notice replaces the one before it for
    /// the same activity (`identifier`).
    case controlIQFocus(identifier: String, title: String, body: String)
    /// The notices to hold for stops a Focus's end left waiting: the whole set, so one no longer in it is
    /// withdrawn, shown or still to come. One changed in place under its identifier replaces it: before its time
    /// with no second alert, as the OS hasn't shown the first; after it, the OS alerts again.
    case controlIQFocusScheduled([ScheduledNotice])
    /// The phone's messages to the Garmin watch stopped going until the app is opened again, or go again.
    case watchStuck(Bool)
}

/// The alert state machine. Pure: it holds the conditions that matter for alerts, works out from them
/// and the user's policy which notifications should be held by the OS, and returns the posts and
/// withdrawals that get the OS there. Every condition lives here and nowhere else.
///
/// Conditions are declarative: the requests that should be held are derived from the state every time,
/// and compared with what was last handed to the OS (`State.posted`), so a repeated or reordered input
/// can't post a notification twice or leave one behind. One-off announcements (how a bolus settled, a
/// refused bolus) are posted once and not tracked.
///
/// Every effect waits in `State.outbox` until the driver acknowledges that it was performed. The driver
/// saves the state before performing anything, so an effect cut off by a crash is performed again on the
/// next launch, and nothing is lost. A post replaces the request with its identifier, so a repeat leaves one
/// notification; a crash between the OS taking a post and the save that acknowledges it shows that one
/// notification twice, the price of never losing one.
public struct AlertEngine: Sendable {
    /// Where one bolus request stands, for alerts.
    public enum BolusPhase: String, Sendable, Hashable, Codable {
        /// Being worked on.
        case inFlight
        /// Its outcome is unknown and nobody has confirmed it on the pump: the notice and the banner show.
        case unknown
        /// Unknown, but the user confirmed on the pump. Nothing shows; if history settles it later, that's
        /// announced.
        case confirmed
    }

    public struct TrackedBolus: Sendable, Hashable, Codable {
        public var key: RemoteBolusLedger.Key
        public var phase: BolusPhase
    }

    public struct Pending: Sendable, Hashable, Codable {
        public var sequence: UInt64
        public var effect: AlertEffect
    }

    /// The durable part: saved after every input.
    public struct State: Sendable, Hashable, Codable {
        public internal(set) var boluses: [RemoteBolusLedger.Key: TrackedBolus] = [:]
        public internal(set) var ledgerUnreadable = false
        /// When the pump stopped being reachable without being asked to disconnect; nil while connected.
        public internal(set) var linkDownSince: Date?
        /// The least time after `linkDownSince` before the first disconnect notice, whatever the user's
        /// delay: a drop the app expects to recover from in seconds (after a probe, or at launch before the
        /// first connection) isn't announced at once even with "immediately".
        public internal(set) var linkDownGrace: TimeInterval = 0
        /// The session closed the link because something was wrong (a different pump answered), so the
        /// requested disconnect that follows is not the user's choice and leaves the pump down.
        public internal(set) var closedAfterFailure = false
        public internal(set) var connectionUnstable = false
        /// When the unstable-connection alert was last raised: it isn't raised again within
        /// `connectionUnstableQuietPeriod`, so a link at the edge of range alerts once, not every few minutes.
        public internal(set) var connectionUnstableRaisedAt: Date?
        public internal(set) var urgentLow = false
        public internal(set) var cgmLost = false
        public internal(set) var pumpAlerts: [PumpAlert] = []
        /// The pump alerts (by notification identifier) a clear from their notification didn't clear: their
        /// notification is shown again saying to clear it on the pump, until the alert ends.
        public internal(set) var clearFailed: Set<String> = []
        /// What was last handed to the OS for the conditions, by identifier.
        public internal(set) var posted: [String: AlertRequest] = [:]
        /// Effects not yet acknowledged as performed, in order.
        public internal(set) var outbox: [Pending] = []
        /// Posts the OS refused (notifications not allowed), by identifier, to post again once allowed.
        public internal(set) var refused: [String: AlertRequest] = [:]
        /// The identifiers of the latest bolus settlements and announcements, newest last, so a stale event
        /// or a remote's resent request can't announce one again.
        public internal(set) var recentlyAnnounced: [String] = []
        /// The bedtime check's notice, held until its wake time.
        public internal(set) var bedtime: BedtimeNotice?
        /// faBolus's quiet mode is on: what the user hasn't let alert while quiet is posted passive.
        public internal(set) var quiet = false
        /// When quiet mode ends by itself; nil while it lasts until it is turned off. Judged here, not only by the
        /// app turning it off, so an alert is loud again from that time even if no timer ran to say so.
        public internal(set) var quietUntil: Date?
        /// The missed meal announced and not yet addressed or expired.
        public internal(set) var missedMeal: MissedMealNotice?
        /// The alerts (by identifier) the user acknowledged while they still hold: they don't repeat. One
        /// that ends is forgotten, so it repeats again if it comes back.
        public internal(set) var acknowledged: Set<String> = []
        /// The most the paired pump lets alerts escalate. Saved, so a relaunch doesn't stop and restart an
        /// alarm that is sounding before the pump is known again.
        public internal(set) var escalationCeiling: AlertEscalation = .none
        /// The notices held for stops a Focus's end left waiting (`controlIQFocusScheduled`).
        public internal(set) var controlIQFocusScheduled: [ScheduledNotice] = []
        /// The phone's messages to the Garmin watch have stopped going (`AlertInput.watchStuck`).
        public internal(set) var watchStuck = false
        var nextSequence: UInt64 = 1

        public init() {}

        // Each field decodes on its own and falls back to empty, the house pattern for persisted blobs: a
        // field added or changed by a later build must not make the whole file unreadable and lose what
        // the last process owed the OS.
        private enum CodingKeys: String, CodingKey {
            case boluses, ledgerUnreadable, linkDownSince, linkDownGrace, closedAfterFailure, connectionUnstable
            case urgentLow, cgmLost, pumpAlerts, clearFailed, posted, outbox, refused, recentlyAnnounced, nextSequence
            case bedtime, quiet, missedMeal, connectionUnstableRaisedAt, acknowledged, escalationCeiling
            case controlIQFocusScheduled, watchStuck, quietUntil
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
                ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
            }
            boluses = field(.boluses, [:])
            ledgerUnreadable = field(.ledgerUnreadable, false)
            linkDownSince = (try? c.decodeIfPresent(Date.self, forKey: .linkDownSince)) ?? nil
            linkDownGrace = field(.linkDownGrace, 0)
            closedAfterFailure = field(.closedAfterFailure, false)
            recentlyAnnounced = field(.recentlyAnnounced, [])
            connectionUnstable = field(.connectionUnstable, false)
            connectionUnstableRaisedAt = (try? c.decodeIfPresent(Date.self, forKey: .connectionUnstableRaisedAt)) ?? nil
            urgentLow = field(.urgentLow, false)
            cgmLost = field(.cgmLost, false)
            pumpAlerts = field(.pumpAlerts, [])
            clearFailed = field(.clearFailed, [])
            posted = field(.posted, [:])
            outbox = field(.outbox, [])
            refused = field(.refused, [:])
            bedtime = (try? c.decodeIfPresent(BedtimeNotice.self, forKey: .bedtime)) ?? nil
            quiet = field(.quiet, false)
            quietUntil = (try? c.decodeIfPresent(Date.self, forKey: .quietUntil)) ?? nil
            missedMeal = (try? c.decodeIfPresent(MissedMealNotice.self, forKey: .missedMeal)) ?? nil
            acknowledged = field(.acknowledged, [])
            escalationCeiling = field(.escalationCeiling, .none)
            controlIQFocusScheduled = field(.controlIQFocusScheduled, [])
            watchStuck = field(.watchStuck, false)
            // Never reuse a sequence number still in the outbox.
            nextSequence = max(field(.nextSequence, 1), (outbox.map(\.sequence).max() ?? 0) + 1)
        }
    }

    public private(set) var state: State
    public private(set) var policy: AlertPolicy
    /// The alarm channels iOS allows, as last read. Not saved: the coordinator reads it before its first run.
    public private(set) var availability: AlarmAvailability

    public init(
        state: State = State(), policy: AlertPolicy = AlertPolicy(), availability: AlarmAvailability = .none
    ) {
        self.state = state
        self.policy = policy
        self.availability = availability
    }

    /// The phone's clock was set by `seconds` (back when negative) while the app ran. The link-down time and
    /// every held fire date move with it, so a disconnect notice still comes the time it should after the
    /// drop, by the real time that passed. The OS was given each fire date as an interval from when it was
    /// posted, so the notifications it holds already fire at those real times.
    public mutating func phoneClockSet(by seconds: TimeInterval) {
        func move(_ request: inout AlertRequest) { request.fireDate?.addTimeInterval(seconds) }
        state.linkDownSince?.addTimeInterval(seconds)
        state.connectionUnstableRaisedAt?.addTimeInterval(seconds)
        state.bedtime?.fireDate?.addTimeInterval(seconds)
        state.bedtime?.until.addTimeInterval(seconds)
        for i in state.controlIQFocusScheduled.indices {
            state.controlIQFocusScheduled[i].fireDate?.addTimeInterval(seconds)
        }
        for id in state.posted.keys { move(&state.posted[id]!) }
        for id in state.refused.keys { move(&state.refused[id]!) }
        for i in state.outbox.indices {
            if case .post(var request) = state.outbox[i].effect {
                move(&request)
                state.outbox[i].effect = .post(request)
            }
        }
    }

    // MARK: - Inputs

    /// Apply `input` at `now`. Returns the effects it added to the outbox, in the order to perform them.
    @discardableResult
    public mutating func handle(_ input: AlertInput, now: Date) -> [Pending] {
        var announcements: [AlertRequest] = []
        switch input {
        case .launched(let ledger, let pumpPaired):
            // The link's instability is per process: a new process's link starts stable and would never
            // report it restored. If the link is still bad, the new one says so again.
            state.connectionUnstable = false
            // A new process is what clears it.
            state.watchStuck = false
            // A new process reports no drop for a pump it never reached (a pending connect never fails), so
            // a paired pump is down from launch until it connects.
            if pumpPaired, state.linkDownSince == nil { linkWentDown(now, grace: Self.expectedRecoveryGrace) }
            reconcile(ledger, afterRelaunch: true, now: now, into: &announcements)
        case .unpaired:
            state.linkDownSince = nil
            state.linkDownGrace = 0
            state.closedAfterFailure = false
            state.connectionUnstable = false
            state.connectionUnstableRaisedAt = nil
            state.pumpAlerts = []
            state.clearFailed = []
            // The next pump sets its own.
            state.escalationCeiling = .none
        case .ledger(let ledger):
            reconcile(ledger, afterRelaunch: false, now: now, into: &announcements)
        case .pump(let event):
            apply(event, now: now, into: &announcements)
        case .glucose(let urgentLow, let cgmLost):
            state.urgentLow = urgentLow
            state.cgmLost = cgmLost
        case .policy(let next):
            policy = next
            // A notice held while the alert is off would come back when it's turned on again, out of date.
            if !next.notifies(.missedMeal) { state.missedMeal = nil }
        case .remoteBolusRefused(let peerId, let requestId, let reason):
            // A remote resends the same request after a reconnect; it is announced once.
            let id = "remoteBolusRejected-\(peerId)-\(requestId)"
            if !state.recentlyAnnounced.contains(id) {
                remember(id)
                announcements += announce(
                    .remoteBolusRejected, .warning, id: id, title: "Remote bolus not delivered", body: reason,
                    now: now)
            }
        case .controlIQFocus(let identifier, let title, let body):
            announcements += announce(.controlIQFocus, .info, id: identifier, title: title, body: body, now: now)
        case .controlIQFocusScheduled(let notices):
            state.controlIQFocusScheduled = notices
        case .watchStuck(let stuck):
            state.watchStuck = stuck
        case .pumpClearFailed(let alert):
            // The alert's own notification comes back saying so (the one the user acted on is gone), at its
            // own level, and goes when the alert does.
            state.clearFailed.insert(Self.pumpAlertIdentifier(alert))
            state.posted[Self.pumpAlertIdentifier(alert)] = nil
        case .tick:
            if let meal = state.missedMeal, meal.expiresAt <= now { state.missedMeal = nil }
        case .bedtime(let notice):
            state.bedtime = notice
        case .quiet(let quiet, let until):
            state.quiet = quiet
            state.quietUntil = quiet ? until : nil
        case .missedMeal(let notice):
            state.missedMeal = notice.flatMap { $0.expiresAt > now ? $0 : nil }
        case .acknowledged(let identifier):
            // Only an alert that is showing, or one the pump reports whose notification is turned off (the full-screen
            // alarm shows those too); acknowledging its repeat is acknowledging it.
            let base = Self.repeatedIdentifier(identifier)
            if state.posted[base] != nil || heldPumpAlertIdentifiers.contains(base) { state.acknowledged.insert(base) }
        case .escalationCeiling(let ceiling):
            state.escalationCeiling = ceiling
        case .alarmAvailability(let next):
            availability = next
        case .notificationsAllowed:
            // A refused condition comes off `posted`, so the diff posts it again if it still holds; a refused
            // announcement is posted again as it was.
            for (id, request) in state.refused.sorted(by: { $0.key < $1.key }) {
                if request.presentsLike(state.posted[id]) {
                    state.posted[id] = nil
                } else if state.posted[id] == nil {
                    announcements.append(request)
                }
            }
            state.refused = [:]
        }
        return commit(announcements, now: now)
    }

    /// The driver performed the effect with this sequence number. `refusedByOS` when the OS refused a
    /// post (notifications not allowed): it is kept to post again once they are.
    public mutating func acknowledge(_ sequence: UInt64, refusedByOS: Bool = false) {
        if refusedByOS, let pending = state.outbox.first(where: { $0.sequence == sequence }),
            case .post(let request) = pending.effect
        {
            state.refused[request.identifier] = request
        }
        state.outbox.removeAll { $0.sequence == sequence }
    }

    private mutating func apply(_ event: PumpEvent, now: Date, into announcements: inout [AlertRequest]) {
        switch event {
        case .linkChanged(let link):
            if link == .connected {
                state.linkDownSince = nil
                state.linkDownGrace = 0
                state.closedAfterFailure = false
            }
        case .disconnected(let reason):
            switch reason {
            case .requested where state.closedAfterFailure:
                // The session closed the link over a failure: the pump is still unreachable.
                state.closedAfterFailure = false
            case .requested:
                // The user or the app closed the link: nothing to alert about.
                state.linkDownSince = nil
                state.linkDownGrace = 0
                state.connectionUnstable = false
            case .afterUnsupportedRequest:
                // Expected after a probe; the pending connect brings it back in seconds.
                linkWentDown(now, grace: Self.expectedRecoveryGrace)
            case .bluetoothUnavailable, .linkLost, .authenticationFailed:
                linkWentDown(now, grace: 0)
            }
        case .linkFailed(.identityMismatch):
            // A different pump answered under the pairing and the session closes the link: the user's pump
            // can't be reached.
            linkWentDown(now, grace: 0)
            state.closedAfterFailure = true
        case .connectionUnstable:
            // Once in the quiet period: the user already knows, and the disconnect notices still say when the
            // pump can't be reached at all.
            if let raised = state.connectionUnstableRaisedAt, now.timeIntervalSince(raised) >= 0,
                now.timeIntervalSince(raised) < Self.connectionUnstableQuietPeriod
            {
                break
            }
            state.connectionUnstable = true
            // Only an alert that's shown starts the quiet period: with its switch off, the user heard nothing.
            if policy.notifies(.pumpConnectionUnstable) { state.connectionUnstableRaisedAt = now }
        case .connectionRestored:
            state.connectionUnstable = false
        case .alertsChanged(let alerts):
            state.pumpAlerts = alerts
            state.clearFailed.formIntersection(alerts.map(Self.pumpAlertIdentifier))
        case .bolusOutcome(let key, let outcome):
            bolusMoved(key, to: outcome, now: now, into: &announcements)
        case .pumpClockSet(let change):
            let id = "pumpClock-\(Int(change.at.timeIntervalSince1970))"
            if !state.recentlyAnnounced.contains(id) {
                remember(id)
                announcements += announce(
                    .pumpClock, .info, id: id, title: PumpClockChange.logbookTitle, body: change.notice, now: now)
            }
        case .linkFailed, .identified, .readingsChanged, .alertDismissed, .pumpFound, .historySync,
            .bolusOutcomesSaved, .bolusLaterPart, .cartridgeProgress:
            break
        }
    }

    /// How long a drop the app expects to recover from is given before the first notice can fire.
    static let expectedRecoveryGrace: TimeInterval = 60
    /// How many settlements and announcements are remembered against repeats.
    static let recentlyAnnouncedCap = 64

    /// The pump stopped being reachable at `now`, unless it already had. A real drop after an expected one
    /// removes the grace.
    private mutating func linkWentDown(_ now: Date, grace: TimeInterval) {
        if state.linkDownSince == nil {
            state.linkDownSince = now
            state.linkDownGrace = grace
        } else if grace == 0 {
            state.linkDownGrace = 0
        }
    }

    private mutating func remember(_ id: String) {
        state.recentlyAnnounced.removeAll { $0 == id }
        state.recentlyAnnounced.append(id)
        if state.recentlyAnnounced.count > Self.recentlyAnnouncedCap {
            state.recentlyAnnounced.removeFirst(state.recentlyAnnounced.count - Self.recentlyAnnouncedCap)
        }
    }

    // MARK: - Boluses

    private mutating func bolusMoved(
        _ key: RemoteBolusLedger.Key, to outcome: BolusOutcome, now: Date, into announcements: inout [AlertRequest]
    ) {
        let tracked = state.boluses[key]
        // A bolus already settled from a ledger read that ran ahead of the events (the session records
        // before it emits) gets late events for its earlier steps; following it again would announce twice.
        if tracked == nil, state.recentlyAnnounced.contains(Self.bolusIdentifier(key)) { return }
        switch outcome {
        case .requested, .accepted, .delivering:
            if tracked == nil { state.boluses[key] = TrackedBolus(key: key, phase: .inFlight) }
        case .unknown:
            state.boluses[key] = TrackedBolus(key: key, phase: tracked?.phase == .confirmed ? .confirmed : .unknown)
        case .delivered, .stopped, .refused, .failed:
            guard let tracked else { return }
            state.boluses[key] = nil
            remember(Self.bolusIdentifier(key))
            announcements += settled(key, from: tracked.phase, to: outcome, afterRelaunch: false, now: now)
        }
    }

    /// Bring the tracked boluses in line with the ledger, which is the authority. An unknown outcome the
    /// engine never saw (a restart turned an in-flight request unknown, or a crash cut off the event) gets
    /// its notice; a tracked one that settled is announced; one the user confirmed loses its notice.
    private mutating func reconcile(
        _ ledger: LedgerView, afterRelaunch: Bool, now: Date, into announcements: inout [AlertRequest]
    ) {
        state.ledgerUnreadable = ledger.unreadable
        var seen = Set<RemoteBolusLedger.Key>()
        for entry in ledger.entries {
            let key = entry.key
            seen.insert(key)
            let tracked = state.boluses[key]
            switch entry.outcome {
            case .unknown:
                let confirmed = entry.confirmedOnPumpAt != nil || tracked?.phase == .confirmed
                state.boluses[key] = TrackedBolus(key: key, phase: confirmed ? .confirmed : .unknown)
            case .requested, .accepted, .delivering:
                if tracked == nil { state.boluses[key] = TrackedBolus(key: key, phase: .inFlight) }
            case .delivered, .stopped, .refused, .failed:
                // A final entry the engine wasn't following is history it has nothing to say about.
                guard let tracked else { continue }
                state.boluses[key] = nil
                remember(Self.bolusIdentifier(key))
                announcements += settled(
                    key, from: tracked.phase, to: entry.outcome, afterRelaunch: afterRelaunch, now: now)
            }
        }
        // An unreadable ledger, or one with no store, says nothing about what it doesn't hold: keep following.
        guard ledger.isComplete else { return }
        for key in state.boluses.keys where !seen.contains(key) { state.boluses[key] = nil }
    }

    /// The announcement for a bolus that reached a final outcome, if one is due.
    ///
    /// A bolus whose outcome was unknown is always announced as a bolus result, whatever it settled to,
    /// because the user was told it was unknown. So is one the previous process was still working on: the
    /// user never saw how it ended. A bolus that ends normally while the app runs is reported where it was
    /// asked for; only a refusal or failure is also posted, as "Bolus not delivered", for a user who
    /// isn't looking at the screen or the watch.
    private func settled(
        _ key: RemoteBolusLedger.Key, from phase: BolusPhase, to outcome: BolusOutcome, afterRelaunch: Bool,
        now: Date
    ) -> [AlertRequest] {
        let id = Self.bolusIdentifier(key)
        let wasUnknown = phase == .unknown || phase == .confirmed
        if !wasUnknown && !afterRelaunch {
            switch outcome {
            case .refused(let reason), .failed(let reason):
                return announce(
                    .bolusDeliveryFailed, .warning, id: id, title: "Bolus not delivered", body: reason, now: now)
            default:
                return []
            }
        }
        let (title, body): (String, String)
        switch outcome {
        case .delivered(let units):
            title = "Bolus delivered"
            body =
                wasUnknown
                ? "Reconciled from pump history: \(formatUnits(units)) delivered."
                : "\(formatUnits(units)) delivered."
        case .stopped(let delivered, let requested):
            title = "Bolus stopped early"
            body =
                wasUnknown
                ? "Reconciled from pump history: \(formatUnits(delivered)) of \(formatUnits(requested)) delivered."
                : "\(formatUnits(delivered)) of \(formatUnits(requested)) delivered."
        case .failed:
            title = "Bolus not delivered"
            body =
                wasUnknown
                ? "Pump history shows this bolus never started (0 U). Re-enter it if you still need it."
                : "A bolus that was interrupted never reached the pump (0 U). Re-enter it if you still need it."
        case .refused(let reason):
            title = "Bolus not delivered"
            body = reason
        case .requested, .accepted, .delivering, .unknown:
            return []
        }
        return announce(
            .bolusReconciliation, outcome.deliveredUnits.map { $0 > 0 } == true ? .info : .warning,
            id: id, title: title, body: body, now: now)
    }

    /// The bolus result notification's identifier: one per request, shared by the unknown notice and the
    /// announcement that replaces it.
    public static func bolusIdentifier(_ key: RemoteBolusLedger.Key) -> String {
        RemoteBolusLedger.reconciliationDedupeKey(peerId: key.peerId, requestId: key.requestId)
    }

    /// The gentle copy for an unknown outcome: never "failed", and what to do.
    public static let unknownOutcomeTitle = "Bolus outcome unknown"
    /// In the paired pump's words (`wording`).
    public static func unknownOutcomeBody(_ wording: PumpWording = .ownScreen) -> String { wording.unknownOutcome }

    /// The words for the paired pump, from the ceiling the alerts keep (saved across launches): a pump whose
    /// alarms the phone must sound (`.critical`) has no screen of its own, the one capability setting both, so it
    /// gets the words that point back to faBolus; any other the words for a pump with its own screen.
    var wording: PumpWording { state.escalationCeiling == .critical ? PumpWording(.mobi) : .ownScreen }

    // MARK: - Pump notifications

    /// What a pump notification says once a clear from the phone failed.
    public static func clearFailedBody(_ wording: PumpWording = .ownScreen) -> String {
        wording.clearFailedNotification
    }

    /// A pump notification's identifier. A malfunction is keyed by its code, because an alarm and a
    /// malfunction on the same bit are two notifications.
    public static func pumpAlertIdentifier(_ alert: PumpAlert) -> String {
        if let code = alert.malfunctionCode { return "pumpalert-malfunction-\(code)" }
        return "pumpalert-\(alert.kind.rawValue)-\(alert.id)"
    }

    // MARK: - Deriving and committing

    public static let connectionUnstableId = "safety.pumpConnectionUnstable"
    /// How long after the unstable-connection alert is raised it isn't raised again.
    public static let connectionUnstableQuietPeriod: TimeInterval = 4 * 3600
    /// One identifier for every missed-meal notice, as Loop uses one: a newer notice replaces the one showing.
    public static let missedMealId = "advice.missedMeal"
    public static let missedMealTitle = "Possible missed meal"
    public static let missedMealBody = "Your glucose is rising as if you ate without a bolus."
    public static let watchStuckId = "watch.stuck"
    public static let watchStuckTitle = "Your watch isn’t getting updates"
    public static let watchStuckBody =
        "Garmin’s software on this iPhone stopped sending to the watch. When no bolus is running, close faBolus from "
        + "the app switcher and open it again."
    public static let cgmDataLossId = "safety.cgmDataLoss"
    /// One a night: a later night's notice replaces the last.
    public static let bedtimeId = "bedtime.check"

    /// The condition requests that should be held right now, by identifier.
    func desired(now: Date) -> [String: AlertRequest] {
        var out: [String: AlertRequest] = [:]
        func add(
            _ category: NotificationBroker.Category, _ severity: AlertSeverity, id: String, title: String,
            body: String, watchBody: String? = nil, fireDate: Date? = nil, pumpAlert: PumpAlert? = nil
        ) {
            let decision = NotificationBroker.decide(
                category, severity: severity, policy: policy, quiet: isQuiet(at: max(fireDate ?? now, now)),
                ceiling: state.escalationCeiling,
                availability: availability, alert: pumpAlert.flatMap(PumpAlertSwitch.init))
            guard var level = decision.level else { return }
            var escalation = decision.escalation ?? .none
            var channel = decision.channel
            // One the OS has shown keeps how it was posted: quiet mode or iOS's permissions changing decides
            // only what is shown from then on, so it neither alerts again for what is showing nor reposts it
            // silently. One still waiting to fire takes the level of now: it hasn't been shown yet.
            if let held = state.posted[id], held.category == category, held.hasFired(by: now) {
                level = held.level
                escalation = held.escalation
                channel = held.channel
            }
            let request = AlertRequest(
                identifier: id, category: category, severity: severity, level: level, escalation: escalation,
                channel: channel, title: title, body: body, watchBody: watchBody, fireDate: fireDate,
                pumpAlert: pumpAlert)
            out[id] = request
            // It repeats while the user's settings, the pump and the category still call for it, until
            // acknowledged. A repeat already sounding keeps going as it was, so re-judging (a new reading, a
            // permission read) can't stop an alarm and start it again.
            guard (decision.escalation ?? .none) >= .repeat, escalation >= .repeat, !state.acknowledged.contains(id)
            else { return }
            let repeatId = Self.repeatIdentifier(id)
            // Unless the user turned off the channel it sounds on: then it goes on, from now, on the next one.
            if let held = state.posted[repeatId], held.repeatsFor == id, held.hasFired(by: now),
                held.channel.map(policy.isChannelOn) ?? true
            {
                out[repeatId] = held
            } else {
                // A new repeat sounds as things are now, whatever the notification it repeats was posted as.
                var repeating = request
                repeating.identifier = repeatId
                repeating.level = decision.level ?? level
                repeating.escalation = decision.escalation ?? escalation
                repeating.channel = decision.channel
                repeating.repeatsFor = id
                repeating.repeatInterval = policy.repeatSeconds(for: category)
                out[repeatId] = repeating
            }
        }
        for bolus in state.boluses.values where bolus.phase == .unknown {
            add(
                .bolusReconciliation, .warning, id: Self.bolusIdentifier(bolus.key), title: Self.unknownOutcomeTitle,
                body: Self.unknownOutcomeBody(wording))
        }
        if state.ledgerUnreadable {
            add(
                .bolusReconciliation, .warning, id: RemoteBolusLedger.unreadableLedgerReconciliationDedupeKey,
                title: Self.unknownOutcomeTitle,
                body: wording.ledgerUnreadableNotification)
        }
        if let down = state.linkDownSince {
            let schedule = DisconnectEscalation.schedule(delay: policy.pumpDisconnectDelay, wording: wording)
            // Only the latest notice already due is posted; one the user has seen is left as it is. Both
            // matter only when the delay changes while the pump is down: without them a shorter delay would
            // post several notices at once, and a longer one would re-post one already delivered.
            func fireDate(_ step: DisconnectEscalation.Step) -> Date {
                down.addingTimeInterval(Swift.max(step.afterSeconds, state.linkDownGrace))
            }
            let latestDue = schedule.last { fireDate($0) <= now }?.id
            for step in schedule {
                if let held = state.posted[step.id], held.hasFired(by: now) {
                    out[step.id] = held
                    continue
                }
                let fireDate = fireDate(step)
                if fireDate <= now && step.id != latestDue { continue }
                add(.pumpDisconnect, .warning, id: step.id, title: step.title, body: step.body, fireDate: fireDate)
            }
        }
        if state.connectionUnstable {
            add(
                .pumpConnectionUnstable, .warning, id: Self.connectionUnstableId,
                title: "Can’t hold a connection to this pump",
                body: "faBolus keeps losing and re-establishing the link to your pump and can’t hold a stable "
                    + "connection. \(DisconnectEscalation.instruction(wording))")
        }
        if state.urgentLow {
            add(
                .urgentLowGlucose, .critical, id: UrgentLowAlarm.dedupeKey, title: UrgentLowAlarm.title,
                body: UrgentLowAlarm.body)
        }
        if state.cgmLost {
            // Shown in the app only this release; the broker refuses it. Kept here so a pump without a
            // screen can turn it into an alert by changing the category alone.
            add(
                .cgmDataLoss, .warning, id: Self.cgmDataLossId, title: "CGM data lost",
                body: "faBolus stopped receiving CGM readings. Check your sensor and transmitter.")
        }
        if let notice = state.bedtime, now < notice.until {
            let severity: AlertSeverity = notice.kind == .allClear ? .info : .warning
            add(
                .bedtimeCheck, severity, id: Self.bedtimeId, title: notice.title, body: notice.body,
                watchBody: notice.watchBody, fireDate: notice.fireDate)
        }
        if let meal = state.missedMeal, meal.expiresAt > now {
            add(
                .missedMeal, .info, id: Self.missedMealId, title: Self.missedMealTitle, body: Self.missedMealBody,
                fireDate: meal.fireDate)
        }
        if state.watchStuck {
            add(
                .watchStuck, .warning, id: Self.watchStuckId, title: Self.watchStuckTitle, body: Self.watchStuckBody)
        }
        for notice in state.controlIQFocusScheduled {
            add(
                .controlIQFocus, .info, id: notice.identifier, title: notice.title, body: notice.body,
                fireDate: notice.fireDate)
        }
        for alert in state.pumpAlerts {
            let id = Self.pumpAlertIdentifier(alert)
            let body =
                state.clearFailed.contains(id)
                ? Self.clearFailedBody(wording) : alert.detail.isEmpty ? "Active pump alert" : alert.detail
            // A malfunction with its full text (a pump with no screen) is too long for the watch's card, which gets
            // what to do and the number instead.
            let watchBody =
                alert.isMalfunction && alert.detail == PumpMalfunctionCopy.detail(bit: alert.id)
                ? PumpMalfunctionCopy.watchDetail : nil
            add(
                NotificationRules.category(for: alert), alert.severity, id: id, title: alert.title, body: body,
                watchBody: watchBody, pumpAlert: alert)
        }
        return out
    }

    /// Whether quiet mode is on at `date`. A notice still to fire is judged by the time it fires, so one due after
    /// quiet mode ends sounds.
    func isQuiet(at date: Date) -> Bool { state.quiet && state.quietUntil.map { date < $0 } ?? true }

    /// A one-off announcement: it isn't a condition anyone acknowledges, so it never repeats.
    private func announce(
        _ category: NotificationBroker.Category, _ severity: AlertSeverity, id: String, title: String, body: String,
        now: Date
    ) -> [AlertRequest] {
        let decision = NotificationBroker.decide(
            category, severity: severity, policy: policy, quiet: isQuiet(at: now))
        guard let level = decision.level else { return [] }
        return [
            AlertRequest(
                identifier: id, category: category, severity: severity, level: level, escalation: .none,
                title: title, body: body)
        ]
    }

    /// The identifier of the request that repeats `identifier` until acknowledged.
    public static func repeatIdentifier(_ identifier: String) -> String { identifier + repeatSuffix }

    /// The alert a repeat's identifier repeats; any other identifier is its own.
    public static func repeatedIdentifier(_ identifier: String) -> String {
        identifier.hasSuffix(repeatSuffix) ? String(identifier.dropLast(repeatSuffix.count)) : identifier
    }

    static let repeatSuffix = "#repeat"

    /// Diff what should be held against what was handed to the OS, then queue the withdrawals, the changed
    /// posts and the announcements, in that order. An announcement that reuses a withdrawn identifier (a
    /// settled bolus replacing its unknown notice) is posted after the withdrawal, so it stands.
    private mutating func commit(_ announcements: [AlertRequest], now: Date) -> [Pending] {
        let desired = desired(now: now)
        var effects: [AlertEffect] = []
        // An identifier an announcement posts again needs no withdrawal first: the post replaces it, and a
        // withdrawal racing the post could remove the announcement.
        let reposted = Set(announcements.map(\.identifier))
        let gone = state.posted.keys.filter { desired[$0] == nil && !reposted.contains($0) }.sorted()
        if !gone.isEmpty { effects.append(.withdraw(gone)) }
        for id in desired.keys.sorted() {
            if let request = desired[id], !request.presentsLike(state.posted[id]) { effects.append(.post(request)) }
        }
        state.posted = desired
        // An acknowledgement lasts only while its alert holds: a pump alert holds while the pump reports it, posted
        // or not, so its full-screen alarm doesn't come back while its notification is off.
        state.acknowledged.formIntersection(Set(desired.keys).union(heldPumpAlertIdentifiers))
        effects += announcements.map(AlertEffect.post)
        var pending: [Pending] = []
        for effect in effects {
            // A post still owed for an identifier that is now withdrawn or posted again is dropped, so a
            // stale request is never shown just before its withdrawal or replacement (after a crash, or
            // while a drain awaits the OS). The new effect itself is always kept: the old post may already
            // be with the OS.
            let superseded: Set<String>
            switch effect {
            case .post(let request): superseded = [request.identifier]
            case .withdraw(let ids): superseded = Set(ids)
            }
            state.outbox.removeAll {
                if case .post(let request) = $0.effect { return superseded.contains(request.identifier) }
                return false
            }
            for id in superseded { state.refused[id] = nil }
            let next = Pending(sequence: state.nextSequence, effect: effect)
            state.nextSequence += 1
            state.outbox.append(next)
            pending.append(next)
        }
        return pending
    }

    // MARK: - Reading

    /// An unknown outcome nobody has confirmed: the in-app banner shows.
    public var hasOpenBolusResult: Bool { state.boluses.values.contains { $0.phase == .unknown } }

    /// Every condition the engine holds, whatever the user's notification settings: what a reader outside
    /// the alert path (the Hue lights) is told, so it never judges a condition a second way. The pump's
    /// notifications come first, in the pump's order.
    public var conditions: [AlertCondition] {
        var all = state.pumpAlerts.map(AlertCondition.pumpAlert)
        if state.urgentLow { all.append(.urgentLowGlucose) }
        if state.cgmLost { all.append(.cgmDataLoss) }
        if hasOpenBolusResult { all.append(.bolusResultUnknown) }
        if state.ledgerUnreadable { all.append(.bolusRecordUnreadable) }
        if let since = state.linkDownSince { all.append(.pumpUnreachable(since: since)) }
        if state.connectionUnstable { all.append(.pumpConnectionUnstable) }
        if state.bedtime?.kind == .report { all.append(.bedtimeCheck) }
        return all
    }

    /// The identifiers of the pump alerts the engine holds, whatever the notification settings.
    var heldPumpAlertIdentifiers: Set<String> { Set(state.pumpAlerts.map(Self.pumpAlertIdentifier)) }

    /// The pump alarm the app shows full screen while it is in front: on a pump whose alarms the phone sounds (a
    /// pump with no screen of its own), the first alarm the pump reports that the user hasn't acknowledged, in the
    /// pump's order. A malfunction has its own full-screen message, so it isn't one. It comes from the conditions,
    /// not the notifications, so turning pump notifications off doesn't hide it; and it is only shown: the
    /// notification, its repeat and the alarm's sound go on as they would without it, and nothing is sent to the
    /// pump. Acknowledging it is acknowledging the alert (`AlertInput.acknowledged`).
    public var fullScreenAlarm: FullScreenAlarm? {
        guard state.escalationCeiling == .critical else { return nil }
        return state.pumpAlerts.first {
            $0.kind == .alarm && !$0.isMalfunction && !state.acknowledged.contains(Self.pumpAlertIdentifier($0))
        }
        .map { FullScreenAlarm(identifier: Self.pumpAlertIdentifier($0), alert: $0) }
    }

    /// The notifications showing at `now`: those held and already fired, most severe first. What the watch
    /// mirrors: a category that is off on the phone is absent here too.
    public func active(now: Date) -> [ActiveAlert] {
        let repeating = Set(state.posted.values.compactMap(\.repeatsFor))
        return state.posted.values.filter { $0.hasFired(by: now) && $0.repeatsFor == nil }
            .map { ActiveAlert($0, repeating: repeating.contains($0.identifier)) }
            .sorted { ($0.severity, $1.identifier) > ($1.severity, $0.identifier) }
    }
}

/// A notification that is showing, for the in-app list and the watch.
public struct ActiveAlert: Sendable, Hashable {
    public var identifier: String
    public var category: NotificationBroker.Category
    public var severity: AlertSeverity
    public var title: String
    public var body: String
    /// The shorter body the watch shows, where the phone's doesn't fit its screen; `nil` shows `body`.
    public var watchBody: String? = nil
    /// The pump notification it mirrors, for a dismiss from the app or the watch.
    public var pumpAlert: PumpAlert?
    /// How the phone posted it and how the watch should: the watch follows the phone, capped at its
    /// vibrating rung.
    public var phoneIntent: NotificationRules.Intent
    public var watchIntent: NotificationRules.Intent
    /// It repeats until acknowledged (and may be sounding an alarm): the app offers to acknowledge it.
    public var repeatsUntilAcknowledged = false

    init(_ request: AlertRequest, repeating: Bool = false) {
        repeatsUntilAcknowledged = repeating
        identifier = request.identifier
        category = request.category
        severity = request.severity
        title = request.title
        body = request.body
        watchBody = request.watchBody
        pumpAlert = request.pumpAlert
        phoneIntent = NotificationRules.Intent(level: request.level)
        watchIntent = Swift.min(phoneIntent, .alert)
    }
}

/// A pump alarm shown full screen in the app until the user acknowledges it (`AlertEngine.fullScreenAlarm`).
public struct FullScreenAlarm: Sendable, Hashable, Identifiable {
    /// The alert's notification identifier, which acknowledging it names.
    public let identifier: String
    public let alert: PumpAlert

    public init(identifier: String, alert: PumpAlert) {
        self.identifier = identifier
        self.alert = alert
    }

    public var id: String { identifier }
    public var title: String { alert.title }
    public var body: String { alert.detail }
}

// MARK: - A saved state read late

extension AlertEngine {
    /// An input held back while the saved state couldn't be read, with the time it happened.
    struct HeldInput: Sendable {
        var input: AlertInput
        var at: Date
    }

    /// The saved state, read only now (a launch before the first unlock couldn't), taking over from
    /// `current`, the engine this process ran from an empty state meanwhile.
    ///
    /// The held inputs are applied to the saved state at the times they happened, so a drop at 02:00 is
    /// down from 02:00 and its notices come when they should. What the OS holds now is the earlier process's
    /// notifications, less posts it still owed, plus this process's own; the diff against that posts only
    /// what is missing and withdraws what is no longer true, so nothing this process already delivered is
    /// delivered again. Announcements the replay makes are kept only when this process didn't make them.
    static func adopting(
        saved: State, policy: AlertPolicy, held: [HeldInput], over current: AlertEngine, ledger: LedgerView,
        now: Date
    ) -> AlertEngine {
        var adopted = AlertEngine(state: saved, policy: policy, availability: current.availability)
        for h in held { adopted.handle(h.input, now: h.at) }
        let conditions = Set(adopted.state.posted.keys)
        let announcedHere = Set(current.state.recentlyAnnounced)
        let replayAnnouncements = adopted.state.outbox.compactMap { pending -> AlertRequest? in
            guard case .post(let request) = pending.effect, !conditions.contains(request.identifier),
                !announcedHere.contains(request.identifier)
            else { return nil }
            return request
        }

        var holds = saved.posted
        for pending in saved.outbox {
            if case .post(let request) = pending.effect { holds[request.identifier] = nil }
        }
        holds.merge(current.state.posted) { $1 }
        adopted.state.posted = holds

        // Still owed: this process's effects not yet performed (with their own sequence numbers, which a
        // drain under way acknowledges), the earlier process's withdrawals of what this process didn't post
        // again, and the replay's announcements this process didn't make.
        var next = max(saved.nextSequence, current.state.nextSequence)
        var outbox = current.state.outbox
        for pending in saved.outbox {
            guard case .withdraw(let ids) = pending.effect else { continue }
            let stale = ids.filter { current.state.posted[$0] == nil }
            guard !stale.isEmpty else { continue }
            outbox.append(Pending(sequence: next, effect: .withdraw(stale)))
            next += 1
        }
        for request in replayAnnouncements {
            outbox.append(Pending(sequence: next, effect: .post(request)))
            next += 1
        }
        adopted.state.outbox = outbox
        adopted.state.nextSequence = next
        adopted.state.refused.merge(current.state.refused) { $1 }
        for id in current.state.recentlyAnnounced { adopted.remember(id) }
        adopted.handle(.ledger(ledger), now: now)
        return adopted
    }

    /// The saved state turned out lost (corrupt): this process's inputs, at their times, from an empty
    /// state, numbered after `current`'s effects so a drain under way can't acknowledge one of these.
    static func rebuilt(
        policy: AlertPolicy, held: [HeldInput], over current: AlertEngine, ledger: LedgerView, now: Date
    ) -> AlertEngine {
        var state = State()
        state.nextSequence = current.state.nextSequence
        var fresh = AlertEngine(state: state, policy: policy, availability: current.availability)
        for h in held { fresh.handle(h.input, now: h.at) }
        for id in current.state.recentlyAnnounced { fresh.remember(id) }
        fresh.handle(.ledger(ledger), now: now)
        return fresh
    }

    /// Forget the repeats sounding with the app's own sound: that sound ended with the process that played
    /// it, so the next run posts them again and a new player starts. An iOS alarm or a Critical Alert lives
    /// in the system and is left as it is, and so is a sound set to play once that was due: its burst played.
    mutating func forgetSoundsOfAnEarlierProcess(now: Date) {
        for (id, request) in state.posted
        where request.repeatsFor != nil && request.channel == .sound
            && (request.repeatInterval != nil || !request.hasFired(by: now))
        {
            state.posted[id] = nil
        }
    }

    /// The OS was told to remove everything: nothing is held, so the next run posts all that holds.
    mutating func forgetPosted() {
        state.posted = [:]
        state.outbox.removeAll {
            if case .withdraw = $0.effect { return true }
            return false
        }
    }
}
