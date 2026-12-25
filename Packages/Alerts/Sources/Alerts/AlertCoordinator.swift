import Foundation
import faBolusCore

/// What the app shows about alerts: the notifications showing (which the watch mirrors), every condition
/// tracked (which status readers such as the Hue lights take), the banners, and the glucose conditions
/// shown in the app only.
public struct AlertSnapshot: Sendable, Hashable {
    /// The notifications showing: what the in-app list and the watch mirror, so a category turned off is
    /// absent.
    public var active: [ActiveAlert]
    /// Every condition being tracked, whatever the notification settings (`AlertEngine.conditions`).
    public var conditions: [AlertCondition]
    public var banners: [InAppBanner]
    /// No fresh glucose from any source. Shown in the app; never a notification this release.
    public var cgmLost: Bool
    public var permission: NotificationPermission
    /// The missed-meal notice showing (turned on, announced, not yet addressed or expired), for the app to
    /// clear it on a bolus and to hand its estimate to the bolus screen.
    public var missedMeal: MissedMealNotice? = nil
    /// The pump alarm to show full screen while the app is in front, until the user acknowledges it.
    public var fullScreenAlarm: FullScreenAlarm? = nil
    /// When each active notification began showing, by its identifier: for the watch link's alert times in the
    /// diagnostics export. One already showing when the app started has none.
    public var raisedAt: [String: Date] = [:]
    /// The user's alert settings, for what the screens say about them.
    public var policy = AlertPolicy()
}

/// The phone's alert pipeline, the authority for alerts.
///
/// It follows the pump session's events and the bolus ledger, judges the glucose conditions, and keeps the
/// OS holding exactly the notifications `AlertEngine` derives. Each input runs the engine, saves its state
/// (with the effects it owes the OS) and only then performs those effects, acknowledging each, so a crash
/// can't lose a notification or post one twice. On launch it performs whatever the last process left
/// unacknowledged.
///
/// Build one at launch, before the pump session starts (so no event is missed), and call `start` with the
/// session's event stream.
public actor AlertCoordinator {
    let store: any AlertPersisting
    let scheduler: any NotificationScheduling
    let ledger: DurableBolusLedger
    let clock: @Sendable () -> Date
    /// The app's monotonic clock, when it gave one: with it a phone clock set while the app runs is
    /// followed (`followPhoneClock`).
    private let sessionClock: SessionClock?
    private var clockSteps = ClockStepDetector()

    private(set) var engine: AlertEngine
    /// There was no state file, or it was corrupt: what an earlier process posted isn't known, so every
    /// notification the app has is withdrawn once at start, the per-request and pump-alert ones included.
    private var startedFresh: Bool
    /// The state file exists but couldn't be read yet (a launch before the first unlock). Nothing is
    /// withdrawn for it and nothing is written over it; it is read again on each input, and once it reads
    /// it is adopted, with the inputs this process has had applied to it again at their own times.
    private var stateDeferred: Bool
    private var deferredInputs: [AlertEngine.HeldInput] = []
    /// The most inputs held while the state can't be read. Inputs whose effect is only their latest value
    /// are kept once each, so only a long run of distinct pump events reaches this; past it the oldest go.
    static let deferredInputsCap = 256
    /// How many inputs are held for the saved state now.
    var heldInputCount: Int { deferredInputs.count }
    /// Nothing is handed to the OS before `start`: inputs that come earlier are applied and owed, and
    /// `start` performs them after its own clean-up, so the clean-up can't remove one of them.
    private var started = false
    private var starting = false
    /// The backup source's state has been given in this process. Until then the glucose conditions aren't
    /// judged: a relaunched process knows nothing of the backup yet, and judging without it would withdraw
    /// an urgent low that is still real.
    private var backupKnown = false
    /// A glucose reading, from the pump or the backup, has been seen in this process. Until then the
    /// conditions the last process left stand: "no reading yet" after a relaunch says nothing about
    /// whether a CGM-lost or urgent low has ended, and withdrawing one only to post it again re-alerts.
    /// If none comes at all, a CGM-lost stays (the data is still lost) and nothing new is posted.
    private var readingSeen = false
    private let tickInterval: TimeInterval?
    private var lastPublished: AlertSnapshot?
    private var raisedAt: [String: Date] = [:]
    private var draining = false
    private var permission = NotificationPermission.notDetermined

    // Glucose inputs, kept so the conditions can be judged again as readings age.
    private var pumpState = PumpState()
    private var backup: GlucoseSourceState?
    private var thresholds = FreshnessThresholds.standard

    private var listener: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var subscribers: [UUID: AsyncStream<AlertSnapshot>.Continuation] = [:]

    /// - Parameters:
    ///   - tickInterval: how often `tick` runs while the app runs, so ageing readings and notices coming due
    ///     are noticed without an event; `nil` leaves it to the caller.
    ///   - uptime: the app's monotonic clock (`SessionClock.uptime`), which shows when the phone's clock is
    ///     set; without it the wall clock is taken as it is.
    public init(
        store: any AlertPersisting, scheduler: any NotificationScheduling, ledger: DurableBolusLedger,
        tickInterval: TimeInterval? = 30, clock: @escaping @Sendable () -> Date = { Date() },
        uptime: (@Sendable () -> Double)? = nil
    ) {
        sessionClock = uptime.map { SessionClock(now: clock, uptime: $0) }
        self.store = store
        self.scheduler = scheduler
        self.ledger = ledger
        self.tickInterval = tickInterval
        self.clock = clock
        var state = AlertEngine.State()
        switch store.loadStateOutcome() {
        case .loaded(let loaded):
            state = loaded
            startedFresh = false
            stateDeferred = false
        case .none:
            startedFresh = true
            stateDeferred = false
        case .notYetReadable:
            startedFresh = false
            stateDeferred = true
        }
        // With a state and no settings, faBolus has run here before and nothing was ever chosen.
        let unsaved = startedFresh ? AlertPolicy() : AlertPolicy.beforeUrgentLowWhileQuiet
        engine = AlertEngine(state: state, policy: store.loadPolicy() ?? unsaved)
    }

    /// Start following `events` (the session's `events()` stream, asked for before the session starts).
    /// Reconciles with the ledger as it loaded and performs anything the last process left owed.
    ///
    /// - Parameter pumpPaired: a pump is paired (`session.pairing != nil`). A paired pump this process hasn't
    ///   reached yet counts as down from now, so a pump that never reconnects after a relaunch is announced.
    public func start(events: AsyncStream<PumpEvent>, pumpPaired: Bool = false) async {
        guard !started, !starting else { return }
        starting = true
        if startedFresh {
            // Only this pipeline posts, so everything held is from an earlier process; what is still true
            // is posted again by the launch run below.
            await scheduler.removeAll()
            // Saved now, so the next launch doesn't take a new install for one from before a default changed.
            if store.loadPolicy() == nil { savePolicy(engine.policy) }
        }
        permission = await scheduler.permission()
        // Before the launch run, so an alarm the last process left sounding is judged with the channels iOS
        // allows now, not as if none were, and one it was sounding itself starts again here.
        engine.forgetSoundsOfAnEarlierProcess(now: clock())
        await run(.alarmAvailability(permission.alarmAvailability))
        // Only now may effects reach the OS: an input that arrived during the clean-up above is owed, and
        // the launch run below performs it after the clean-up, never before.
        started = true
        starting = false
        await run(.launched(ledgerView(), pumpPaired: pumpPaired))
        await retryRefused()
        listener = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.receive(event)
            }
        }
        if let tickInterval {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(tickInterval))
                    guard let self else { return }
                    await self.tick()
                }
            }
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        ticker?.cancel()
        ticker = nil
    }

    /// The first launch of the new app (the wipe of the old app's data): remove every notification the
    /// old app left pending or delivered, which survive an update and would otherwise fire, and start from
    /// a fresh state and the default settings. Call before `start`.
    public func resetForFreshInstall() async {
        guard !started, !starting else { return }
        await scheduler.removeAll()
        engine = AlertEngine()
        startedFresh = false
        stateDeferred = false
        deferredInputs = []
        save()
        savePolicy(engine.policy)
    }

    // MARK: - Inputs

    /// One session event. Internal so tests can wait for its effects.
    func receive(_ event: PumpEvent) async {
        if case .readingsChanged(_, let state) = event {
            pumpState = state
            await judgeGlucose()
            return
        }
        await run(.pump(event))
        if case .bolusOutcome = event {
            // The event names one request; the ledger is the authority for all of them.
            await run(.ledger(ledgerView()))
        }
    }

    /// The backup CGM source's state changed. Call it with `nil` at launch when there is no backup source.
    public func backupGlucoseChanged(_ state: GlucoseSourceState?) async {
        backup = state
        backupKnown = true
        await judgeGlucose()
    }

    /// The user forgot the pump (after `session.forgetPairing()`): its disconnect, instability and alerts
    /// are withdrawn.
    public func pairingForgotten() async {
        await run(.unpaired)
    }

    /// The user's freshness windows changed.
    public func freshnessChanged(_ thresholds: FreshnessThresholds) async {
        self.thresholds = thresholds
        await judgeGlucose()
    }

    /// The bedtime check's notice changed (`BedtimePlanner.notice`). It is held until its wake time, and goes
    /// when it is `nil`.
    public func bedtimeNoticeChanged(_ notice: BedtimeNotice?) async {
        await run(.bedtime(notice))
    }

    /// faBolus's quiet mode turned on or off, and when it ends by itself. What is already posted keeps its level.
    public func quietChanged(_ quiet: Bool, until: Date? = nil) async {
        await run(.quiet(quiet, until: until))
    }

    /// The ledger changed outside a session event: after the user confirms an outcome on the pump.
    public func ledgerChanged() async {
        await run(.ledger(ledgerView()))
    }

    /// The phone refused a remote's bolus request before it reached the pump.
    public func remoteBolusRefused(peerId: String, requestId: String, reason: String) async {
        await run(.remoteBolusRefused(peerId: peerId, requestId: requestId, reason: reason))
    }

    /// The user acknowledged an alert: from its notification (a tap, a swipe or an action), Stop on its alarm,
    /// or the app. It stops repeating and its alarm stops; the notification stays while the alert holds.
    /// `identifier` may be the alert's or its repeat's.
    public func acknowledge(_ identifier: String) async {
        await run(.acknowledged(identifier))
    }

    /// The paired pump's alert escalation ceiling (`PumpCapabilities.maxAlertEscalation`), when it is known
    /// or changes. A pump with its own screen keeps it at `.none`, so nothing repeats.
    public func escalationCeilingChanged(_ ceiling: AlertEscalation) async {
        guard ceiling != engine.state.escalationCeiling else { return }
        await run(.escalationCeiling(ceiling))
    }

    /// Ask iOS to let faBolus sound alarms (AlarmKit), when it hasn't been asked. The answer shows in the next
    /// snapshot's permission.
    public func requestAlarmAuthorization() async {
        await scheduler.requestAlarmAuthorization()
        await tick()
    }

    /// The escalation ceiling in force.
    public var escalationCeiling: AlertEscalation { engine.state.escalationCeiling }

    /// What faBolus couldn't do with Exercise or Sleep for a Focus or a Shortcut (`ControlIQFocusCopy`,
    /// `ControlIQShortcutCopy`). The notice for one activity replaces its last.
    public func controlIQFocusNotice(identifier: String, title: String, body: String) async {
        await run(.controlIQFocus(identifier: identifier, title: title, body: body))
    }

    /// The notices to hold for stops a Focus's end left waiting, each shown at its time, or at once with none;
    /// one no longer in the set is withdrawn, shown or still to come, and one changed under its identifier
    /// replaces it.
    public func controlIQFocusScheduledChanged(_ notices: [ScheduledNotice]) async {
        await run(.controlIQFocusScheduled(notices))
    }

    /// The phone's messages to the Garmin watch stopped going, or go again (`WatchLinkState.sendsStuck`).
    public func watchStuckChanged(_ stuck: Bool) async {
        guard stuck != engine.state.watchStuck else { return }
        await run(.watchStuck(stuck))
    }

    /// A clear from a pump alert's notification didn't clear it; the user is told to clear it on the pump.
    public func pumpClearFailed(_ alert: PumpAlert) async {
        await run(.pumpClearFailed(alert))
    }

    /// Re-judge everything that depends on time: readings ageing, a scheduled notice coming due. Call it
    /// every so often while the app runs, and when it comes to the foreground.
    /// The missed-meal check announced a meal, or the one showing was addressed (Bolus, Dismiss or a swipe on the
    /// phone or the watch, or any bolus delivered while it showed): nil withdraws it everywhere.
    public func missedMealChanged(_ notice: MissedMealNotice?) async {
        await run(.missedMeal(notice))
    }

    public func tick() async {
        permission = await scheduler.permission()
        if permission.alarmAvailability != engine.availability {
            await run(.alarmAvailability(permission.alarmAvailability))
        }
        await retryRefused()
        // Notices come due and readings age with no event: the engine runs whether or not glucose can be
        // judged yet.
        if await !judgeGlucose() { await run(.tick) }
    }

    /// Post again what the OS refused, once it lets the app post (authorized, or provisional).
    private func retryRefused() async {
        guard !engine.state.refused.isEmpty else { return }
        switch permission.authorization {
        case .authorized, .provisional, .ephemeral: await run(.notificationsAllowed)
        case .notDetermined, .denied: break
        }
    }

    // MARK: - Policy

    public var policy: AlertPolicy { engine.policy }

    /// Save and apply new settings. Turning a category off withdraws what it is showing; turning one on
    /// posts what it should be showing now.
    public func setPolicy(_ policy: AlertPolicy) async {
        savePolicy(policy)
        await run(.policy(policy))
    }

    private func savePolicy(_ policy: AlertPolicy) {
        do { try store.savePolicy(policy) } catch {
            alertsLog.error("alert policy not saved: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Reading

    public var snapshot: AlertSnapshot {
        followPhoneClock()
        return AlertSnapshot(
            active: engine.active(now: clock()), conditions: engine.conditions,
            banners: InAppBanner.current(
                openBolusResult: engine.hasOpenBolusResult, ledgerUnreadable: engine.state.ledgerUnreadable,
                permission: permission),
            cgmLost: engine.state.cgmLost, permission: permission,
            missedMeal: engine.active(now: clock()).contains { $0.category == .missedMeal }
                ? engine.state.missedMeal : nil,
            fullScreenAlarm: engine.fullScreenAlarm, raisedAt: raisedAt, policy: engine.policy)
    }

    /// Every later snapshot. Each call returns its own stream.
    public func snapshots() -> AsyncStream<AlertSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<AlertSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        subscribers[id] = continuation
        continuation.yield(snapshot)
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    // MARK: - Running the engine

    /// Returns whether the conditions were judged (and the engine run).
    @discardableResult
    private func judgeGlucose() async -> Bool {
        // A LOW is a reading too: the backup reports it apart, as `belowRangeAt`.
        if pumpState.glucose != nil || backup?.latest != nil || backup?.belowRangeAt != nil { readingSeen = true }
        guard backupKnown, readingSeen else { return false }
        let now = clock()
        let urgentLow = UrgentLowAlarm.isActive(pumpState: pumpState, source: backup, thresholds: thresholds, now: now)
        // Lost when the newest reading from any source is stale; no reading at all is "no data".
        let newest = [pumpState.glucose?.agedFrom, backup?.latest?.agedFrom].compactMap { $0 }.max()
        let cgmLost = newest.map { GlucoseFreshness.isStale($0, thresholds: thresholds, now: now) } ?? false
        await run(.glucose(urgentLow: urgentLow, cgmLost: cgmLost))
        return true
    }

    private func ledgerView() async -> LedgerView {
        LedgerView(await ledger.ledger, block: await ledger.block)
    }

    private func run(_ input: AlertInput) async {
        await adoptSavedStateIfReadable()
        followPhoneClock()
        if stateDeferred { hold(input, at: clock()) }
        let before = engine.state
        engine.handle(input, now: clock())
        // Most inputs (a routine reading) change nothing; only a change is written.
        if engine.state != before { save() }
        publish()
        guard started else { return }
        await drain()
    }

    /// The phone's clock being set shows as a change in the wall clock less the monotonic one; the engine's
    /// times move by the same step. A few seconds' change is the clocks drifting.
    private func followPhoneClock() {
        guard let sessionClock, let step = clockSteps.step(sessionClock) else { return }
        engine.phoneClockSet(by: step)
        raisedAt = raisedAt.mapValues { $0.addingTimeInterval(step) }
        for i in deferredInputs.indices { deferredInputs[i].at.addTimeInterval(step) }
        save()
    }

    /// Keeps an input for the saved state, once it can be read. A tick changes nothing to replay. An input
    /// whose effect is only its latest value replaces the one before it; the list is capped past that.
    private func hold(_ input: AlertInput, at: Date) {
        if case .tick = input { return }
        if let kind = Self.latestOnlyKind(input) {
            deferredInputs.removeAll { Self.latestOnlyKind($0.input) == kind }
        }
        deferredInputs.append(AlertEngine.HeldInput(input: input, at: at))
        // Past the cap the oldest go, but never the launch or an unpairing: the replay rests on those.
        while deferredInputs.count > Self.deferredInputsCap,
            let oldest = deferredInputs.firstIndex(where: { !Self.keptPastTheCap($0.input) })
        {
            deferredInputs.remove(at: oldest)
            alertsLog.error("alert state still unreadable: the oldest held input dropped")
        }
    }

    private static func keptPastTheCap(_ input: AlertInput) -> Bool {
        switch input {
        case .launched, .unpaired: true
        default: false
        }
    }

    /// Inputs the engine takes as the whole current value (it keeps no history of them): only the latest
    /// one matters for the replay.
    private static func latestOnlyKind(_ input: AlertInput) -> String? {
        switch input {
        case .glucose: "glucose"
        case .ledger: "ledger"
        case .policy: "policy"
        case .notificationsAllowed: "notificationsAllowed"
        case .missedMeal: "missedMeal"
        case .pump(.alertsChanged): "pumpAlerts"
        case .bedtime: "bedtime"
        case .quiet: "quiet"
        case .escalationCeiling: "escalationCeiling"
        case .alarmAvailability: "alarmAvailability"
        case .controlIQFocusScheduled: "controlIQFocusScheduled"
        case .watchStuck: "watchStuck"
        case .launched, .unpaired, .pump, .remoteBolusRefused, .pumpClearFailed, .tick, .acknowledged,
            .controlIQFocus:
            nil
        }
    }

    /// Adopts a saved state that couldn't be read at launch, once it can be (`AlertEngine.adopting`).
    /// Done once: the held inputs are taken and the flag cleared before the only suspension that can follow,
    /// and the read of the ledger before them is checked again after it, so a run that came in meanwhile
    /// (unlock brings pump, glucose and ledger inputs together) never adopts a second copy over the first.
    private func adoptSavedStateIfReadable() async {
        guard stateDeferred else { return }
        let outcome = store.loadStateOutcome()
        if case .notYetReadable = outcome { return }
        let ledger = await ledgerView()
        guard stateDeferred else { return }
        let held = deferredInputs
        stateDeferred = false
        deferredInputs = []
        let now = clock()
        switch outcome {
        case .notYetReadable:
            return
        case .loaded(let saved):
            engine = AlertEngine.adopting(
                saved: saved, policy: store.loadPolicy() ?? engine.policy, held: held, over: engine, ledger: ledger,
                now: now)
            save()
        case .none:
            // It turned out to be lost (corrupt) after all, so what the earlier process posted isn't known:
            // everything held is withdrawn, as on a fresh start, and what this process's inputs call for is
            // posted again. Before `start`, its own clean-up does the withdrawing.
            // The policy file is read again too: it may have been locked at launch as well.
            engine = AlertEngine.rebuilt(
                policy: store.loadPolicy() ?? engine.policy, held: held, over: engine, ledger: ledger, now: now)
            // `start` withdraws everything itself, unless it has already passed that step (it's under way).
            guard started || starting else {
                startedFresh = true
                save()
                return
            }
            save()
            await scheduler.removeAll()
            // Whatever was posted before the removal is gone: the next run posts all that still holds.
            engine.forgetPosted()
            engine.handle(.tick, now: clock())
            save()
        }
    }

    private func save() {
        // A state that couldn't be read yet is never written over: once readable, it is adopted.
        guard !stateDeferred else { return }
        do { try store.saveState(engine.state) } catch {
            // Still perform the effects: an alert that isn't posted is worse than one that might be posted
            // again after a crash.
            alertsLog.error("alert state not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// Perform the outbox in order, one effect at a time. Only one drain runs; an input that arrives while
    /// one is awaiting the OS adds to the outbox, and the running drain picks it up.
    private func drain() async {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while let next = engine.state.outbox.first {
            var refusedByOS = false
            switch next.effect {
            case .post(let request):
                do { try await scheduler.add(request, now: clock()) } catch {
                    // Not retried now: the OS refusing a request (notifications not allowed) won't change by
                    // asking again. The banner tells the user, and it is posted again once they're allowed.
                    refusedByOS = true
                    alertsLog.error(
                        "\(request.identifier, privacy: .public) not posted: \(String(describing: error), privacy: .public)"
                    )
                }
            case .withdraw(let identifiers):
                await scheduler.remove(identifiers: identifiers)
            }
            engine.acknowledge(next.sequence, refusedByOS: refusedByOS)
            save()
        }
    }

    /// Publish the snapshot when it differs from the last one, including when only time changed it (a
    /// scheduled notice came due).
    private func publish() {
        var current = snapshot
        // Which of those showing at the first publish are new isn't known.
        if let lastPublished {
            let before = Set(lastPublished.active.map(\.identifier))
            let now = clock()
            raisedAt = current.active.reduce(into: [:]) {
                $0[$1.identifier] = before.contains($1.identifier) ? raisedAt[$1.identifier] : now
            }
            current.raisedAt = raisedAt
        }
        guard current != lastPublished else { return }
        lastPublished = current
        for continuation in subscribers.values { continuation.yield(current) }
    }
}
