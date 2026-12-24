import Foundation
import TandemBLE
import TandemLink
import TandemMessages
import faBolusCore
import os

let sessionLog = Logger(subsystem: "com.fabolus.app", category: "session")

/// The one owner of everything the app does with the pump.
///
/// It runs TandemKit's link (`PumpConnection`), keeps `PumpState`, reads the pump on a priority queue,
/// delivers boluses through the durable ledger, syncs history into the history store, reads and dismisses
/// the pump's alerts, and reports every change as a `PumpEvent`. Nothing about the pump is kept anywhere
/// else: the link's own state lives in `PumpConnection`, the bolus outcomes in `DurableBolusLedger`, and
/// everything the session knows here, in this actor.
///
/// One request goes to the pump at a time, in priority order: cancel, then the steps of a delivery, then
/// a dose's input refresh, the user's own actions, alerts, routine status, settings, history. A delivery
/// holds the link from permission to InitiateBolus, so no read slips between its steps; only a cancel
/// goes ahead of it.
///
/// The session never times anything with a sleeping task: a tick (`tick()`, run by `start` every few
/// seconds while the app runs, and after every link event) does whatever has come due by the clock. A
/// suspended app gets no ticks; the next link event or foreground catches up.
///
/// The delegate shape follows LoopKit's `PumpManager` (state, events, deliver, cancel), so a LoopKit
/// adapter stays possible.
public actor PumpSession {
    public struct Configuration: Sendable {
        /// Timed reads. The pump's notices bring each change's reads as it happens, and every read is one more
        /// exchange the pump's battery pays for. Alerts are read on connecting, on a notice, while a bolus
        /// goes, on coming to the foreground and when the pump's log shows a notification raised or cleared;
        /// those showing are read with the status too, because whether the pump raises a notice when a
        /// notification clears is unconfirmed (`readShowingAlerts`). Status is read every 4 minutes, so a
        /// value that hasn't changed stays inside the shortest stale window (5 minutes: IOB, and the shortest
        /// pump-status choice). Settings every 10 min, and what they bring that's shown (Control-IQ, the CGM
        /// session) is judged on a window at least that long (`FreshnessThresholds.settingsStatusStaleAfter`).
        public var statusInterval: TimeInterval = 4 * 60
        /// While a bolus goes, from any source, alerts are read every 15 s and status every 60 s, which
        /// faBolus adds: an occlusion then shows within seconds, and a bolus started on the pump stays
        /// shown as going.
        public var alertIntervalWhileBolusing: TimeInterval = 15
        public var statusIntervalWhileBolusing: TimeInterval = 60
        public var settingsInterval: TimeInterval = FreshnessThresholds.settingsReadInterval
        /// How often the user's pump settings and Sleep schedules are read again within a connection.
        public var userSettingsInterval: TimeInterval = 60 * 60
        /// How often the pump's clock is read: every minute, with the history sync below.
        public var clockInterval: TimeInterval = 60
        /// How often a delivering bolus's status is read.
        public var deliveryPollInterval: TimeInterval = 1
        /// A delivering bolus with no successful status read for this long has an unknown outcome. A lost reply
        /// is given up on only at its `requestDeadline`, so this lies halfway between one deadline and two: one
        /// lost reply never makes the outcome unknown, and two in a row do, whatever the deadline.
        public var deliveryStatusSilence: TimeInterval { requestDeadline * 1.5 }
        /// A bolus still reported active after this long is left to history. Guess: far past any bolus.
        public var deliveryTrackingLimit: TimeInterval = 30 * 60
        /// How often an extended bolus's later part is polled once its now part has ended. It runs up to 8
        /// hours, so not every second; the cancel button doesn't wait for a poll.
        public var extendedPollInterval: TimeInterval = 30
        /// Routine history sync, every minute. A sync with nothing new is one read, of the log's status. A
        /// sync runs until the phone holds the pump's whole log.
        public var historySyncInterval: TimeInterval = 60
        /// Records each sync request asks for.
        public var historySyncBatch = 30
        /// Records each page of a search that settles a bolus asks for: 250, though the request's count is a
        /// byte.
        public var historyPageSize = 250
        /// In the background, history syncs stop once the pump's battery is at this percent or below, and
        /// start again once it is above `lowBatteryResumeAbove`. A sync in the
        /// foreground, and a search that settles a bolus, still run.
        public var lowBatteryPauseAt = 20
        public var lowBatteryResumeAbove = 30
        /// A history page is complete when every record arrived, or when frames stop for this long.
        public var historyPageQuiet: TimeInterval = 2.5
        public var historyPageLimit: TimeInterval = 15
        /// Settling an unknown bolus from history: how many pages back, how far before the acceptance
        /// the search must reach to call the bolus absent, how often, and how many tries a connection.
        public var reconcileMaxPages = 8
        public var reconcileMargin: UInt32 = 10 * 60
        public var reconcileInterval: TimeInterval = 2 * 60
        public var reconcileAttemptsPerConnection = 5
        /// How many times, in all and across launches, the pump's log is searched for one unknown bolus.
        public var reconcileSearchesPerEntry = 10
        /// A sync with a request the pump answered with no record isn't counted as synced: it's run again
        /// after this long, at most this many times in a row, then finishes with that part still missing.
        public var historyEmptyRetryAfter: TimeInterval = 60
        public var historyEmptyRetries = 3
        /// How soon an unknown bolus the pump still reports active is looked at again.
        public var reconcileWhileDelivering: TimeInterval = 15
        /// How often a bolus outcome that couldn't be saved is saved again (the old app's interval).
        public var ledgerSaveRetry: TimeInterval = 5
        /// The ticker's rhythm while nothing is in flight, and while a bolus or history page is.
        public var idleTick: TimeInterval = 5
        public var busyTick: TimeInterval = 0.5
        /// Whether each class of pump acts on a remote clear (`RemoteClearing.knownClasses`; tests set rows).
        public var remoteClearClasses = RemoteClearing.knownClasses
        /// How long the pump has to answer a request, any request: one 60 s timer. One request
        /// is on the wire at a time, so a cancel queued behind a request the pump doesn't answer waits up to
        /// this long.
        public var requestDeadline: TimeInterval = 60
        /// How long a search's history page request this pump hasn't answered before has, when it goes while a
        /// bolus is followed (`isSettlingSearchPage`): a pump that stays silent on it holds a cancel queued behind
        /// it no longer than this, not a whole `requestDeadline`. A pump acknowledges a page request at once and
        /// streams the records after, so this is a few times the time to an answer.
        public var searchPageDeadlineWhileFollowing: TimeInterval = 5
        /// The pump's clock is set to the phone's local time once it is this far off, on a pump whose
        /// capabilities have the app follow the phone's clock.
        public var clockTolerance: TimeInterval = 60
        /// After a clock change held back (a bolus, an unsettled outcome, history not all held) or refused, how
        /// long before it is tried again.
        public var clockRetryAfter: TimeInterval = 5 * 60
        /// The phone's time zone, for its local time: the pump's clock follows the phone's, time zone changes
        /// included. The system's zone as it changes, the one the app's screens show times in.
        public var timeZone: @Sendable () -> TimeZone = { TimeZone.autoupdatingCurrent }
        /// The models the session connects to and delivers to. The app keeps `.thisBuild`; a test may narrow or
        /// widen it, together with the link's `supportedModels`.
        public var support: PumpSupport = .thisBuild
        #if DEBUG
        /// DEBUG builds only: the Debug menu's delay on one request (`RequestDelay`); nil for none.
        public var requestDelay: RequestDelay?
        #endif

        public init() {}
    }

    enum Priority: Int, Comparable {
        case cancel = 0, delivery, doseInputs, user, essential, reconcile, alerts, status, settings, history, probe

        static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
    }

    struct Job {
        let id: UInt64
        let message: any TandemMessages.Message
        let allowing: OperationRisk
        let priority: Priority
        let owner: UUID?
        let deadline: Double
        /// Nil for a read nobody waits on: its reply still updates the state.
        let continuation: CheckedContinuation<RequestResult, Never>?
        /// Answered as not sent, rather than sent, once a bolus is being prepared, started or followed
        /// (`withdrawHeldWrites`).
        var notDuringBolus = false
        /// When it was queued, and how long it may wait for its turn before it is answered as not sent; nil
        /// waits as long as it takes.
        var queuedAt = Uptime(seconds: 0)
        var longestWait: TimeInterval?
    }

    /// The management writes that go one at a time: a second press while one is under way sends nothing.
    enum ManagementWrite: Hashable {
        case findMyPump, unpair, cgm, therapy, suspend
        /// Exercise, Sleep and the sleep schedules, one kind: a schedule save changes when Sleep runs, and each
        /// is checked against the reads the other's read-back brings.
        case controlIQ
        /// The low insulin level and Auto-Off, saved as a pair: two saves interleaved would leave the pump with one
        /// save's level and the other's Auto-Off.
        case pumpAlarms
        /// The reminders: each save's mask is worked out from the reminders read before it.
        case pumpReminders
        /// The CGM alerts, likewise: each save's mask is worked out from the alerts read before it.
        case pumpCGMAlerts
    }

    // MARK: Dependencies

    /// The phone's own link, and the way through a watch that holds the pump's pairing, if there is one.
    let phoneLink: any PumpLink
    let watchLink: (any WatchHeldPump)?
    /// The one the pairing goes by. Only one of them ever has a pump to connect to.
    var connection: any PumpLink { isWatchLed ? watchLink ?? phoneLink : phoneLink }
    /// The watch holds the pump, and this phone reaches it through the watch. As the stored pairing says, but not while
    /// this phone looks for a pump of its own.
    public private(set) var isWatchLed = false
    /// The pump the watch holds, as far as it has said. Kept while the watch is away: it holds it all the same.
    var watchHolding: WatchHolding?
    var watchedDelivery = WatchedDelivery()
    /// Who held the pump by the last `pumpHolderChanged`, or at launch.
    var toldHolder = PumpHolder.phone
    var isAskingWatch = false
    /// A watch that can hold a pump has been heard of since launch.
    public internal(set) var watchCanHoldPump = false
    let ledger: DurableBolusLedger
    let store: any PumpSessionPersisting
    let secrets: PairingSecrets
    let historySink: (any PumpHistorySink)?
    /// The phone's wall clock, for stamps only (`SessionClock`).
    let clock: @Sendable () -> Date
    private let monotonic: @Sendable () -> Double
    let config: Configuration
    /// The models this session connects to and delivers to: the one place the app's state takes them from
    /// too, so an empty `PumpState` made before the first event never disagrees with the session's.
    public nonisolated let support: PumpSupport

    // MARK: State

    public internal(set) var state = PumpState()
    /// The windows readings are judged on, the user's choice.
    public internal(set) var freshness: FreshnessThresholds
    var record: PumpSessionRecord
    var alertLists = PumpAlertLists()
    var basalParts = PumpBasalParts()
    /// A remote-clear trial whose alert was still showing on the read right after the clear, waiting for a
    /// later read to say whether it stayed.
    var pendingTrial: PendingRemoteClearTrial?
    var clockSteps = ClockStepDetector()
    /// The pump's clock as last read, and when by `uptime`.
    var pumpClock: (pumpTime: UInt32, at: Uptime)?
    /// The identity the link reported for the current connection; nil while not ready.
    var identity: TandemLink.PumpIdentity?
    /// The connection's identity checks passed: a t:slim X2 with the trusted serial.
    var identityTrusted = false
    /// The grace-period read was asked for the alert 32 now raised. Cleared when the alert goes and when the
    /// link drops; a read the pump left unanswered is asked again once it's no longer resting.
    var graceReadAsked = false
    /// The alert kinds read on this connection: a clear waiting for the pump is judged against these, never
    /// against a list kept from an earlier connection.
    var alertKindsReadThisConnection: Set<PumpAlertKind> = []
    var pendingPairing: PendingPairing?
    var retriedRejectedPairing = false
    /// Whether the app is in the foreground, as last told.
    var appActive = false
    /// The pump's battery fell to the pause level and hasn't yet climbed past the resume level.
    var batteryLow = false
    /// When the last bolus was sent to the pump, and who sent it (its ledger peer ID).
    var lastDelivery: (at: Uptime, peerId: String)?
    /// The phone-clock time the last bolus was sent to the pump, placed by the monotonic time since: a phone
    /// clock set since moves it too, so it stays comparable with a remote's stamp, which a watch takes from
    /// the phone's clock.
    public var lastDeliveryAt: Date? {
        lastDelivery.map { clock().addingTimeInterval(-uptime().timeIntervalSince($0.at)) }
    }

    // Send queue
    var queue: [Job] = []
    var sending = false
    var nextJobID: UInt64 = 1
    var exclusiveOwner: UUID?
    /// Cancels under way: while there is one, only a cancel's requests, a delivery's own steps and a
    /// followed bolus's status reads go.
    var cancelsUnderWay = 0
    /// Changes under way that no bolus may start during (an unpair): `deliver` refuses while there is one.
    var bolusHolds = 0
    /// The management writes under way (`ManagementWrite`).
    var writesUnderWay: Set<ManagementWrite> = []

    // Timing
    var due: [ReadGroup: Uptime] = [:]
    /// When each group was last read this connection: the faster reads while a bolus goes count from it.
    var lastScheduled: [ReadGroup: Uptime] = [:]
    /// Routine reads the pump has left unanswered since it last answered them, this connection: how many in a
    /// row, and when the last one was given up on.
    var unanswered: [MessageKey: (count: Int, at: Uptime)] = [:]
    var connectedAt: Uptime?
    /// When coming to the foreground last read the alerts.
    var lastForegroundAlertRead: Uptime?
    /// When a remote's deliberate action last sent UserInteraction.
    var lastRemoteInteraction: Uptime?
    /// When the app coming to the foreground last sent UserInteraction.
    var lastForegroundInteraction: Uptime?
    static let foregroundAlertReadGap: TimeInterval = 60
    /// The link's hold window: until a connection has held this long, it holds back untested commands.
    var holdWindow: TimeInterval = 10
    var onceThisConnection: Set<ReadGroup> = []

    /// When the bolus status is read again after a bolus's expected end, on a pump that never replays a notice
    /// it raised while the link was down (`PumpReadPlan.bolusRereadAfterExpectedEnd`).
    var bolusEndReread: (bolusId: Int, at: Uptime)?
    /// The last PumpStatus bitmask read on this connection, on a pump whose plan reads it.
    var lastPumpStatus: UInt32?
    /// The malfunction read after a cleared notification isn't asked again before this, after it ended without
    /// an answer.
    var malfunctionRereadNotBefore: Uptime?
    /// The malfunctions standing when their code was last asked for, this connection.
    var malfunctionCodeAskedFor: Set<Int>?
    /// When new malfunction bits started waiting for the lists to be read (`readListsForPendingMalfunctions`).
    var pendingMalfunctionsSince: Uptime?

    // Delivery
    var delivery: DeliveryInProgress?
    /// Requests a cancel was aimed at before their delivery began (`cancelBolus(for:)`): each is stopped before
    /// anything reaches the pump if it arrives. The newest few only: one that never arrives is never sent.
    var cancelledBeforeDelivery: [RemoteBolusLedger.Key] = []
    /// The bolus followed by CurrentBolusStatus: one all now, or an extended bolus's now part.
    var tracked: TrackedBolus?
    /// An extended bolus whose now part has ended, followed by ExtendedBolusStatus while its later part runs.
    /// Kept apart from `tracked` so a bolus all now can be followed alongside it.
    var trackedLater: TrackedBolus?
    /// The phone is following a bolus, in either slot.
    var followingBolus: Bool { tracked != nil || trackedLater != nil || !watchedDelivery.going.isEmpty }
    /// A followed bolus's own polls read CurrentBolusStatus every second, so the routine reads leave it out. Not so
    /// for an extended bolus's later part, polled by ExtendedBolusStatus: only a routine read then shows a bolus
    /// started on the pump itself, which would otherwise go unseen for as long as the later part runs. Nor for one that
    /// the watch follows: this phone's own polls aren't the ones that read it.
    var pollingBolusStatus: Bool { tracked != nil }
    /// The bolus the latest bolus status reported requesting or delivering, and when that reply arrived.
    var activeBolusSeen: (bolusId: Int, at: Uptime)?

    // History
    var historyBusy = false
    var historyWaiters: [(sync: Bool, continuation: CheckedContinuation<Void, Never>)] = []
    /// Clears waiting for the pump to be reachable, each until its deadline.
    typealias LinkWaiter = (kind: PumpAlertKind, deadline: Uptime, continuation: CheckedContinuation<Void, Never>)
    var linkWaiters: [LinkWaiter] = []
    /// Waiting for the paired pump's link to come back before it is unpaired (`reconnectToPairedPump`).
    var reconnectWaiters: [(deadline: Uptime, continuation: CheckedContinuation<Void, Never>)] = []
    /// `stop()` has run: nothing opens the link again, and no wait is started that only the ticker would end.
    var stopped = false
    var page: PageCollector?
    /// Whether the last page asked for was lost to a link drop: its failed request can reach the sync before
    /// the session hears of the drop, and the sync then pauses rather than calling it an error.
    var pageLostToADrop = false
    /// Whether the last page a sync asked for was withdrawn (`withdrawHeldSyncPage`): the sync then pauses, even if
    /// the bolus followed has ended by the time it sees the page missing.
    var pageWithdrawn = false
    public internal(set) var historySync: HistorySyncState = .idle(lastSynced: nil)
    public internal(set) var historyEvents: [HistoryEvent] = []
    var reconcileAttempts = 0
    /// Syncs in a row that a request answered with no record kept from finishing.
    var emptySyncRetries = 0
    var reconciling = false
    /// The CGM reading the calculator snapshot was last read again for (`readSnapshotForNewReading`).
    var snapshotReadForReading: Date?
    /// The CGM reading the home-screen mirror was last read or asked for (`readArrowForNewReading`).
    var arrowAskedForReading: Date?
    /// Dose preparations under way: each reads the snapshot again itself when its CGM read brings a new
    /// reading, so none is queued behind it meanwhile.
    var preparingDose = 0
    /// A temp rate start or stop is out, with its read-back: a second one isn't sent until both are in.
    var tempRateWriteUnderway = false
    /// A profile write is out, with its read of every slot after: a second one isn't sent until both are in, nor
    /// a temp rate, and no bolus starts meanwhile.
    var profileWriteUnderway = false
    /// The profile write out has passed its last check and is queued or sent: a dose preparation waits for it.
    var profileWriteQueued = false
    /// Dose preparations waiting for the profile write out to end before they read the dose's inputs.
    var profileWriteWaiters: [CheckedContinuation<Void, Never>] = []
    /// A delivery limits save is out, with its reads after: a second one isn't sent until it ends, nor a profile
    /// write.
    var deliveryLimitsWriteUnderway = false
    /// A Control-IQ settings save is out, with its read after: a second one isn't sent until it ends, nor a profile
    /// write.
    var controlIQSettingsWriteUnderway = false
    /// A quick bolus settings save is out, with its read after: a second one isn't sent until it ends, nor a profile
    /// write.
    var quickBolusWriteUnderway = false
    /// A pump sounds save is out, with its reads after: a second one isn't sent until it ends.
    var pumpSoundsWriteUnderway = false
    /// When the last temp rate write's read-back came in whole (the basal's flags, and the temp rate when they
    /// show one); nil when it didn't. What the app shows from then on is what the pump runs.
    public internal(set) var tempRateReadBackAt: Date?
    /// When the last Exercise or Sleep write's read of Control-IQ came in whole; nil when it didn't.
    public internal(set) var controlIQReadBackAt: Date?
    /// When the last sleep schedule save's read of the schedules came in whole; nil when it didn't.
    public internal(set) var sleepSchedulesReadBackAt: Date?
    /// The profile read: what is wanted, and the chain under way.
    var profileReading = ProfileReading()
    /// Every profile slot, read for the profiles screens.
    var profileSlots = ProfileSlotsReading()
    /// The pump's clock is being set to the phone's (`followPhoneTime`).
    var clockChanging = false
    /// When the clock may be tried again after a change that was held back or refused.
    var clockRetryNotBefore: Uptime?
    /// A clock write the pump may have taken, until the clock is read again: it is read before anything signed
    /// goes, or every later signed reply, a bolus's included, would read as stale against the clock the link
    /// expects, and before any history is placed.
    var pumpClockUnsure = false
    /// The last clock read made for an unsure clock didn't come back (`runQueue`).
    var clockReadMissed = false
    /// What the app's settings allow the session to write on its own (the pump's clock); nil until told.
    var managementAccess: AccessPolicy.AccessContext?
    #if DEBUG
    /// DEBUG builds only: the control messages sent, newest last (`ControlMessageLogEntry`).
    public internal(set) var controlMessageLog: [ControlMessageLogEntry] = []
    /// DEBUG builds only: the Debug menu's delay on one request.
    public internal(set) var requestDelay: RequestDelay?
    /// DEBUG builds only: a developer write is out, so a second isn't sent beside it.
    var developerWriteUnderway = false
    #endif
    var nextReconcileAt: Uptime?
    /// When to read the pump's records after it came from the watch (`readRecordsOfTakenPump`), and how many reads on
    /// this connection said nothing more.
    var nextTakeoverReadAt: Uptime?
    var takeoverReads = 0
    var readingTakeover = false
    var nextLedgerSaveAt: Uptime?
    var savingLedger = false
    /// The last retry failed too; logged once, not every retry.
    var ledgerSaveFailing = false

    // Events
    var subscribers: [UUID: AsyncStream<PumpEvent>.Continuation] = [:]
    var linkEvents: Task<Void, Never>?
    private var watchEvents: Task<Void, Never>?
    var ticker: Task<Void, Never>?

    struct PendingPairing {
        let peripheralID: UUID
        let model: faBolusCore.PumpModel
        let advertisedName: String?
        let credentials: PairingCredentials
    }

    /// - Parameters:
    ///   - connection: the app's one link, created at launch with the pump's restore identifier.
    ///   - watchLink: the way to a pump whose pairing a watch holds.
    ///   - ledger: the app's one durable ledger.
    ///   - clock: the wall clock and the monotonic one. Tests pass the scripted clock's.
    public init(
        connection: any PumpLink, watchLink: (any WatchHeldPump)? = nil, ledger: DurableBolusLedger,
        store: any PumpSessionPersisting,
        secrets: PairingSecrets, historySink: (any PumpHistorySink)?, freshness: FreshnessThresholds = .standard,
        configuration: Configuration = Configuration(), clock: SessionClock = .system
    ) {
        phoneLink = connection
        self.watchLink = watchLink
        self.ledger = ledger
        self.store = store
        self.secrets = secrets
        self.historySink = historySink
        self.freshness = freshness
        self.config = configuration
        support = configuration.support
        self.clock = clock.now
        monotonic = clock.uptime
        record = store.load() ?? PumpSessionRecord()
        isWatchLed = record.pairing?.scheme == .watch
        if isWatchLed { toldHolder = .watch(nil) }
        var support = configuration.support
        support.isThroughWatch = isWatchLed
        state = PumpState(support: support)
        if let pairing = record.pairing { state.model = pairing.model }
        historySync = .idle(lastSynced: record.lastHistorySync)
        #if DEBUG
        requestDelay = configuration.requestDelay
        #endif
    }

    // MARK: - Lifecycle

    /// Starts listening to the link and reconnects to the stored pairing. Call once, at launch, before
    /// any view appears, and then `setAppActive` on every scene change.
    ///
    /// - Parameter runTicker: run the clock-driven work on a timer. Tests drive `tick()` themselves.
    public func start(runTicker: Bool = true) async {
        guard linkEvents == nil else { return }
        linkEvents = listen(to: await phoneLink.happenings, throughWatch: false)
        if let watchLink { watchEvents = listen(to: await watchLink.happenings, throughWatch: true) }
        if runTicker {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let interval = await self.tickInterval
                    try? await Task.sleep(for: .seconds(interval))
                    await self.tick()
                }
            }
        }
        await loadSavedEvents()
        await connectToStoredPairing()
    }

    private func listen(to stream: AsyncStream<PumpLinkEvent>, throughWatch: Bool) -> Task<Void, Never> {
        Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.heard(event, throughWatch: throughWatch)
            }
        }
    }

    /// The one way or the other from now on. The way left is closed, and what it still says isn't heard.
    private func goThroughWatch(_ goes: Bool) async {
        guard goes != isWatchLed else { return }
        let left = connection
        isWatchLed = goes
        state.support = currentSupport
        if identity != nil { disconnected(.requested) }
        if state.link != .disconnected {
            state.link = .disconnected
            emit(.linkChanged(.disconnected))
        }
        await left.stop()
    }

    private func heard(_ event: PumpLinkEvent, throughWatch: Bool) async {
        switch event {
        case .watchHolds(let holding): return await watchSays(holding)
        case .watchWantsPump(let id): return await watchWantsPump(id)
        case .watchGave(let bolus): return await watchGave(bolus)
        case .watchedBolus(let name, let said): return await watchedBolus(name, said)
        case .watchIsThere(let isThere): return await watchIsThere(isThere)
        case .link, .dropped: break
        }
        // What the other link still has to say is of a pump this session no longer reaches that way.
        guard throughWatch == isWatchLed else { return }
        switch event {
        case .link(let event): await handle(event)
        case .dropped(let reason): disconnected(reason)
        case .watchHolds, .watchWantsPump, .watchGave, .watchedBolus, .watchIsThere: break
        }
    }

    /// Closes the link and stops the session's work. Waiting requests are answered.
    public func stop() async {
        stopped = true
        ticker?.cancel()
        ticker = nil
        await connection.stop()
        // After the link is closed, so a clear waiting for the pump ends as not reachable.
        resumeLinkWaiters(all: true)
    }

    /// Tell the session whenever the app enters or leaves the foreground, including `true` at launch in
    /// the foreground: the link assumes the background until told, because a background relaunch may
    /// never be told.
    public func setAppActive(_ active: Bool) async {
        let cameForward = active && !appActive
        appActive = active
        await connection.setAppActive(active)
        // The stored pairing's code rejected once is tried once more on the next foreground: one
        // misread rejection mustn't leave the app with no pump until a relaunch.
        if active, !retriedRejectedPairing, pendingPairing == nil,
            case .failed(.authenticationRejected) = await connection.phase
        {
            retriedRejectedPairing = true
            await connectToStoredPairing()
        }
        // The user is looking: the pump's notifications are read now, so one cleared on the pump while the
        // app was in the background doesn't wait for a notice or the next status read.
        // Not again within a minute of the last: the app can go in and out of the foreground many times a
        // minute (Control Center, the app switcher), and each read is an exchange the pump's battery pays for.
        if active, state.link.isConnected, identity != nil,
            lastForegroundAlertRead.map({ uptime().timeIntervalSince($0) >= Self.foregroundAlertReadGap }) ?? true
        {
            lastForegroundAlertRead = uptime()
            due[.alerts] = uptime()
        }
        if cameForward { foregroundInteraction() }
        tick()
    }

    /// Changes the freshness windows (a user setting).
    public func setFreshness(_ thresholds: FreshnessThresholds) {
        freshness = thresholds
    }

    /// Forget the recorded support evidence for a command, so it is tried again (a developer setting).
    /// The pairing's copy is replaced at once, so a reconnect can't merge the forgotten evidence back.
    public func retest(_ key: MessageKey) async {
        await connection.retest(key)
        record.support = await connection.support
        saveRecord()
    }

    /// A command the developer retest setting offers.
    public struct RetestableCommand: Sendable, Equatable, Identifiable {
        public enum Reason: Sendable, Equatable {
            /// This pump is recorded not to answer it, so it's never sent.
            case unsupported
            /// A drop after an error counted one strike against it; another makes it unsupported.
            case suspected
            /// It drew the undefined error code past the retry budget on this connection.
            case sittingOut
        }
        public let key: MessageKey
        /// The request's name where the session sends it, else its opcode.
        public let name: String
        public let reason: Reason
        public var id: MessageKey { key }
    }

    /// What the retest setting lists for the last pump the link identified, by name.
    public func retestableCommands() async -> [RetestableCommand] {
        let (current, last) = await (connection.identity, connection.lastIdentity)
        let (support, sittingOut) = await (connection.support, connection.sittingOut)
        // Field by field, as the link's own retest does: a connection still in its handshake hasn't read
        // the unit yet.
        guard let unit = current?.unit ?? last?.unit else { return [] }
        let model = current?.model ?? last?.model
        let apiVersion = current?.apiVersion ?? last?.apiVersion
        var reasons: [MessageKey: RetestableCommand.Reason] = [:]
        for key in (support.recorded[unit] ?? [:]).keys {
            let entry = support.entry(for: key, unit: unit, model: model, apiVersion: apiVersion)
            if entry.status == .unsupported {
                reasons[key] = .unsupported
            } else if entry.suspected {
                reasons[key] = .suspected
            }
        }
        for key in sittingOut where reasons[key] == nil { reasons[key] = .sittingOut }
        return reasons.map { key, reason in
            RetestableCommand(
                key: key, name: Self.commandNames[key] ?? "opcode \(key.opCode) (\(key.characteristic))",
                reason: reason)
        }
        .sorted { $0.name < $1.name }
    }

    /// Every command the session sends, by name.
    static let commandNames: [MessageKey: String] = {
        var names: [MessageKey: String] = [:]
        for plan in [PumpReadPlan.tslim, .mobi] {
            for read in ReadGroup.allCases.flatMap({ $0.reads(plan) }) + NoticeReads.table(plan).flatMap(\.1) {
                names[MessageKey(read)] = String(describing: type(of: read))
            }
        }
        let others: [any TandemMessages.Message.Type] = [
            DismissNotificationRequest.self, HistoryLogRequest.self, HistoryLogStatusRequest.self,
            LastBolusStatusV2Request.self, CancelBolusRequest.self, BolusPermissionRequest.self,
            BolusPermissionReleaseRequest.self, InitiateBolusRequest.self, RemoteBgEntryRequest.self,
            RemoteCarbEntryRequest.self, CgmStatusV2Request.self, CGMStatusCRequest.self, TempRateStatusRequest.self,
            HighestAamRequest.self, LastBolusStatusV3Request.self, PumpStatusRequest.self, SnoozeSettingsRequest.self,
            ActiveAamBitsRequest.self, FindMyPumpRequest.self, DisconnectPumpRequest.self, ChangeTimeDateRequest.self,
            SetG6TransmitterIdRequest.self, StartDexcomG6SensorSessionRequest.self,
            StopDexcomCGMSensorSessionRequest.self, SetDexcomG7PairingCodeRequest.self, SuspendPumpingRequest.self,
            ResumePumpingRequest.self, EnterChangeCartridgeModeRequest.self, ExitChangeCartridgeModeRequest.self,
            EnterFillTubingModeRequest.self, ExitFillTubingModeRequest.self, FillCannulaRequest.self,
            RemindersRequest.self, SetLowInsulinAlertRequest.self, SetAutoOffAlertRequest.self,
            SetBgReminderRequest.self, SetMissedMealBolusReminderRequest.self, SetSiteChangeReminderRequest.self,
            CGMGlucoseAlertSettingsRequest.self, CGMRateAlertSettingsRequest.self, CGMOORAlertSettingsRequest.self,
            CgmHighLowAlertRequest.self, CgmRiseFallAlertRequest.self, CgmOutOfRangeAlertRequest.self,
            PumpGlobalsRequest.self, SetPumpAlertSnoozeRequest.self, SetPumpSoundsRequest.self
        ]
        for type in others { names[MessageKey(type)] = String(describing: type) }
        return names
    }()

    public var pairing: StoredPairing? { record.pairing }

    // MARK: - Events

    /// Every later event, in order. Each call returns its own stream.
    public func events() -> AsyncStream<PumpEvent> {
        let id = UUID()
        // Unbounded: a consumer that falls behind must still get every bolus outcome and disconnect.
        let (stream, continuation) = AsyncStream<PumpEvent>.makeStream(bufferingPolicy: .unbounded)
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        subscribers[id] = continuation
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    func emit(_ event: PumpEvent) {
        for c in subscribers.values { c.yield(event) }
    }

    func emitReadings(_ changed: Set<PumpState.Reading>) {
        guard !changed.isEmpty else { return }
        emit(.readingsChanged(changed, state))
        if changed.contains(.alerts) {
            emit(.alertsChanged(state.alerts?.value ?? []))
            resumeLinkWaiters()
        }
    }

    /// The pump on this connection is known, so what it takes can be judged. The link shows as connected a moment
    /// before.
    public var knowsConnectedPump: Bool { state.link.isConnected && connectedAt != nil }

    /// Now, on the session's monotonic clock: what every interval and deadline is timed on.
    func uptime() -> Uptime { Uptime(seconds: monotonic()) }

    /// The phone's clock being set shows as a change in the wall clock less the monotonic one. The readings'
    /// stamps, which are the phone's clock where the pump gives no time of its own (IOB, the calculator
    /// settings), move by the same step, so none looks younger than it is after the clock is set back, and a
    /// reading taken before a dose's refresh still reads as before it. Called before anything is stamped or
    /// judged; a few seconds' change is the clocks drifting.
    func followPhoneClock() {
        guard let step = clockSteps.step(SessionClock(now: clock, uptime: monotonic)) else { return }
        sessionLog.log("phone clock set by \(step, privacy: .public) s")
        state.phoneClockSet(by: step)
        basalParts.phoneClockSet(by: step)
        alertLists.phoneClockSet(by: step)
        snapshotReadForReading?.addTimeInterval(step)
        arrowAskedForReading?.addTimeInterval(step)
        // The readings themselves didn't change, so no alerts-changed event: only their times did.
        emit(.readingsChanged(Set(PumpState.Reading.allCases), state))
    }

    /// The pump-clock anchor as of now: the last clock read, placed by the monotonic time since it, before
    /// the phone's clock now. A phone clock set since the read moves no pump-stamped time, so a reading's age
    /// stays the pump's own (`now` minus its placed time is the pump's time since it).
    var anchor: PumpClockAnchor? {
        guard let pumpClock else { return nil }
        return PumpClockAnchor(
            pumpTime: pumpClock.pumpTime,
            phoneTime: clock().addingTimeInterval(-uptime().timeIntervalSince(pumpClock.at)))
    }

    // MARK: - Persistence

    func saveRecord() {
        do { try store.save(record) } catch {
            sessionLog.error("pump session record not saved: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Send queue

    /// Sends `message` when its turn comes and returns how it ended. Every request goes through here, so
    /// priorities hold at each slot and a delivery's steps can't be interleaved.
    ///
    /// - Parameters:
    ///   - deadline: how long the pump has to answer it, when not `requestDeadline`.
    ///   - notDuringBolus: answer it as not sent if a bolus is being prepared, started or followed when its
    ///     turn comes (`withdrawHeldWrites`).
    ///   - longestWait: answer it as not sent if its turn hasn't come this long after it was queued.
    func exchange(
        _ message: any TandemMessages.Message, allowing: OperationRisk = .read, priority: Priority,
        owner: UUID? = nil, deadline: TimeInterval? = nil, notDuringBolus: Bool = false,
        longestWait: TimeInterval? = nil
    ) async -> RequestResult {
        await withCheckedContinuation { continuation in
            append(
                message, allowing: allowing, priority: priority, owner: owner,
                deadline: deadline ?? config.requestDeadline, notDuringBolus: notDuringBolus,
                longestWait: longestWait, continuation)
        }
    }

    /// Queues reads nobody waits on, in order.
    func enqueue(_ reads: [any TandemMessages.Message], priority: Priority) {
        for read in reads {
            append(read, allowing: .read, priority: priority, owner: nil, deadline: config.requestDeadline, nil)
        }
    }

    private func append(
        _ message: any TandemMessages.Message, allowing: OperationRisk, priority: Priority, owner: UUID?,
        deadline: Double, notDuringBolus: Bool = false, longestWait: TimeInterval? = nil,
        _ continuation: CheckedContinuation<RequestResult, Never>?
    ) {
        let id = nextJobID
        nextJobID += 1
        var job = Job(
            id: id, message: message, allowing: allowing, priority: priority, owner: owner, deadline: deadline,
            continuation: continuation)
        job.notDuringBolus = notDuringBolus
        job.queuedAt = uptime()
        job.longestWait = longestWait
        queue.append(job)
        runQueue()
    }

    func resumeQueue() { runQueue() }

    /// A write that mustn't go during a bolus is checked again when its turn comes, not only when it was
    /// asked for: it may have waited behind a bolus's own requests (an untested write waits while a bolus is
    /// followed, an extended bolus's later part included, which can be hours), and going out then would act
    /// long after the press, during the bolus it was refused for. It is answered as not sent instead, as is
    /// one that has waited longer than its own limit. Nothing reached the pump, so nothing happened there.
    private func withdrawHeldWrites() {
        let bolusGoing = bolusUnderway || preparingDose > 0
        let now = uptime()
        let withdrawn = queue.filter { job in
            (job.notDuringBolus && bolusGoing)
                || job.longestWait.map { now.timeIntervalSince(job.queuedAt) > $0 } == true
        }
        guard !withdrawn.isEmpty else { return }
        let ids = Set(withdrawn.map(\.id))
        queue.removeAll { ids.contains($0.id) }
        for job in withdrawn { job.continuation?.resume(returning: .notSent(.cancelled)) }
    }

    private func runQueue() {
        withdrawHeldWrites()
        guard !sending, let index = nextJobIndex() else { return }
        var job = queue[index]
        // After a clock write whose outcome is unknown, the clock is read first, with the job's own priority and
        // owner so a delivery holding the link takes it; the job waits its turn behind it. A read that doesn't
        // come back lets the next signed job go (a cancel mustn't wait behind read after read); the one after it
        // tries the read again.
        let readClockFirst = pumpClockUnsure && job.message.props.signed && !clockReadMissed
        if pumpClockUnsure, job.message.props.signed, clockReadMissed { clockReadMissed = false }
        if readClockFirst {
            job = Job(
                id: nextJobID, message: TimeSinceResetRequest(), allowing: .read, priority: job.priority,
                owner: job.owner, deadline: config.requestDeadline, continuation: nil)
            nextJobID += 1
        } else {
            queue.remove(at: index)
        }
        sending = true
        if job.message is HistoryLogRequest { pageRequestSent() }
        let connection = connection
        #if DEBUG
        let delay = requestDelay?.wait(before: job.message, deadline: job.deadline)
        #endif
        Task {
            #if DEBUG
            // Before the request goes, holding the queue as a slow link would. The hold counts against the
            // request's own deadline: what is left of it goes with the send, and a hold as long as the deadline
            // ends the request as timed out with nothing sent, so the path after an unanswered request can be
            // tried.
            if let delay {
                try? await Task.sleep(for: .seconds(min(delay, job.deadline)))
                guard delay < job.deadline else {
                    self.finished(job, .unknown(.timedOut))
                    return
                }
            }
            let deadline = job.deadline - (delay ?? 0)
            #else
            let deadline = job.deadline
            #endif
            let result = await connection.send(job.message, allowing: job.allowing, deadline: deadline)
            self.finished(job, result)
        }
    }

    private func finished(_ job: Job, _ linkResult: RequestResult) {
        sending = false
        let result = Self.authenticated(linkResult)
        if pumpClockUnsure, job.message is TimeSinceResetRequest {
            if case .reply = result {} else { clockReadMissed = true }
        }
        // A clock write the pump may have taken, its answer lost or accepted, leaves the clock unsure in this
        // same step, before the next job goes: a signed job sent now would otherwise go without the clock read
        // first, and a reply placed now would use the clock as it was before the change.
        if job.message is ChangeTimeDateRequest, !Self.clockWriteRefused(result) {
            if case .notSent = result {} else { markClockUnsure() }
        }
        if case .reply(let reply) = result {
            unanswered[MessageKey(job.message)] = nil
            applyReply(reply.message, waited: job.continuation != nil)
        } else if job.continuation == nil, case .unknown(.timedOut) = result {
            let key = MessageKey(job.message)
            let misses = (unanswered[key]?.count ?? 0) + 1
            unanswered[key] = (misses, uptime())
            // Alerts have no routine read to try again: one the pump left unanswered is asked again soon.
            if due[.alerts] == nil, ReadGroup.alerts.reads(readPlan).contains(where: { MessageKey($0) == key }) {
                due[.alerts] = uptime().addingTimeInterval(config.alertIntervalWhileBolusing)
            }
            // A copy queued while this one waited (its group came due meanwhile) rests too.
            if restingAfterNoAnswer(job.message, now: uptime()) {
                queue.removeAll { $0.continuation == nil && MessageKey($0.message) == key }
            }
        }
        // Any end but an answer, an op-77 or a refusal included, ends a profile read's chain. A read someone
        // waits on (the profiles screens' read of every slot) is that caller's to end, not the chain's.
        if case .reply = result {} else if job.continuation == nil { profileRequestFailed(job.message) }
        if job.message is MalfunctionStatusRequest {
            if case .reply = result {
                malfunctionRereadNotBefore = nil
            } else {
                malfunctionRereadNotBefore = uptime().addingTimeInterval(config.requestDeadline)
            }
        }
        releasePendingMalfunctions(after: job, result: result, now: uptime())
        #if DEBUG
        logControlMessage(job.message, result)
        #endif
        job.continuation?.resume(returning: result)
        runQueue()
    }

    /// A signed reply whose signature didn't verify could be another app's reply on the same characteristic
    /// (possible only on a pump whose policy takes such replies, a Mobi), so nothing in it is the pump's word.
    /// It ends the request as unanswered: a dose request's outcome is then unknown, never a success or a
    /// refusal, and no other signed write is read as done or refused from it either.
    static func authenticated(_ result: RequestResult) -> RequestResult {
        guard case .reply(let reply) = result, reply.unverifiedSignature else { return result }
        return .unknown(.invalidReply)
    }

    /// While a delivery holds the link only its own steps and a cancel go; otherwise the highest priority,
    /// first come first served within one.
    ///
    /// Until the connection has held, only what's needed now goes out: a cancel, a delivery, a dose's
    /// inputs, the user's own actions and the essential reads. The rest waits for the hold, so a new
    /// connection never starts with a burst (one t:slim drops 2 s after pairing, cause unknown), and an untested
    /// command waits for it here rather than in the link, where it would hold up everything behind it, a
    /// cancel included. While a bolus is being followed no untested read goes out either: a probe's op-77
    /// can drop the link. Stop Insulin goes whatever is recorded against it, as the link sends it: held, it would
    /// be answered as not sent while the bolus it is meant to stop goes on. A delivery's own steps are left to
    /// the link: holding one back here would let a cancel overtake the InitiateBolus it is meant to stop. While a
    /// cancel is under way no routine read goes, so none can take the wire between its requests. A tick sends
    /// what has come due.
    func nextJobIndex() -> Int? {
        let held = connectedAt.map { uptime().timeIntervalSince($0) >= holdWindow } ?? true
        let eligible = queue.indices.filter { i in
            let job = queue[i]
            if job.owner == nil {
                if !held, job.priority > .essential { return false }
                // A cancel and a bolus's own status reads are never held back.
                if job.priority > .delivery, !Self.stopsInsulin(job.message), isUntested(job.message),
                    !held || (followingBolus && !Self.isSettlingSearchPage(job))
                {
                    return false
                }
            }
            // A bolus's own status reads still go: holding them could make its outcome unknown.
            if cancelsUnderWay > 0, job.owner == nil, job.priority > .delivery { return false }
            guard let owner = exclusiveOwner else { return true }
            return queue[i].owner == owner || queue[i].priority == .cancel
        }
        return eligible.min { (queue[$0].priority, queue[$0].id) < (queue[$1].priority, queue[$1].id) }
    }

    /// A request that stops insulin: a bolus cancel or a suspend.
    static func stopsInsulin(_ message: any TandemMessages.Message) -> Bool {
        message is CancelBolusRequest || message is SuspendPumpingRequest
    }

    /// A history page asked for by a search settling a bolus (`searchHistory`, at `.reconcile`), which goes while
    /// a bolus is followed even before this pump has answered one: held, it would leave a bolus that ended (a
    /// bolus all now cancelled during an extended bolus's later part, whose last-bolus record doesn't settle it)
    /// in flight until the bolus followed ends, blocking the next bolus. A sync's pages, and every other untested
    /// request, are still held, and so is a search's page this pump's class is suspected of rejecting, which goes
    /// as a probe. One that goes has a short deadline (`searchPageDeadlineWhileFollowing`). What it risks on a
    /// pump that can't page its log is in docs/ASSUMPTIONS.md.
    static func isSettlingSearchPage(_ job: Job) -> Bool {
        job.priority == .reconcile && job.message is HistoryLogRequest
    }

    /// The bolus this connection's latest bolus status reported requesting or delivering. One reported on an
    /// earlier connection may have ended since.
    var activeBolusThisConnection: Int? {
        guard let seen = activeBolusSeen, let connectedAt, seen.at >= connectedAt else { return nil }
        return seen.bolusId
    }

    func isSuspected(_ message: any TandemMessages.Message) -> Bool {
        guard let identity else { return false }
        let entry = record.support.entry(
            for: MessageKey(message), unit: identity.unit, model: identity.model, apiVersion: identity.apiVersion)
        return entry.status == .untested && entry.suspected
    }

    func isUntested(_ message: any TandemMessages.Message) -> Bool {
        guard let identity else { return false }
        return record.support.entry(
            for: MessageKey(message), unit: identity.unit, model: identity.model, apiVersion: identity.apiVersion
        ).status == .untested
    }

    /// Answers every queued request that hasn't gone out, as the link would for a dropped connection.
    func failQueued() {
        let waiting = queue
        queue.removeAll()
        for job in waiting { job.continuation?.resume(returning: .notSent(.connectionLost)) }
    }

    /// A routine read the pump left unanswered twice in a row isn't asked again for one request deadline. One
    /// request is on the wire at a time and the essential reads come due every deadline, so without the gap a
    /// read the pump never answers would hold the wire for good, and nothing below it (the alert reads, the
    /// history search that settles an unknown bolus) would ever go. One lost reply alone rests nothing: the
    /// read goes again at its next turn.
    func restingAfterNoAnswer(_ read: any TandemMessages.Message, now: Uptime) -> Bool {
        guard let miss = unanswered[MessageKey(read)], miss.count >= 2 else { return false }
        return now.timeIntervalSince(miss.at) < config.requestDeadline
    }

    func isQueued(_ type: (some TandemMessages.Message).Type) -> Bool {
        let key = MessageKey(type)
        return queue.contains { MessageKey($0.message) == key }
    }

    /// Applies any reply that carries pump state, whoever asked for it.
    /// - Parameter waited: someone waits on this reply (`exchange`).
    func applyReply(_ message: any TandemMessages.Message, waited: Bool = false) {
        followPhoneClock()
        let now = clock()
        if let time = message as? TimeSinceResetResponse {
            pumpClock = (time.currentTime, uptime())
            pumpClockUnsure = false
            clockReadMissed = false
        }
        if let status = message as? CurrentBolusStatusResponse {
            let before = activeBolusSeen?.bolusId
            activeBolusSeen = status.isActive && status.bolusId > 0 ? (status.bolusId, uptime()) : nil
            planBolusEndReread(status, firstSeen: before != status.bolusId)
        }
        let plan = readPlan
        let changed = PumpReadings.apply(
            message, to: &state, alerts: &alertLists, basal: &basalParts,
            context: .init(receivedAt: now, anchor: anchor, plan: plan))
        emitReadings(changed)
        readAfterBasalFlags(message, plan: plan)
        readAfterPumpStatus(message)
        readMalfunctionsAfterAClear()
        readListsForPendingMalfunctions()
        readMalfunctionCode()
        // TempRate is read when the home screen shows a temp rate: its percent is shown with it. Only
        // after a mirror: a TempRate the pump refuses would otherwise go again after every other reply.
        if plan.basal == .homeScreenMirror, message is HomeScreenMirrorResponse, basalParts.needsTempPercent,
            !isQueued(TempRateRequest.self),
            !restingAfterNoAnswer(TempRateRequest(), now: uptime())
        {
            let read = TempRateRequest()
            enqueue([read], priority: isSuspected(read) ? .probe : .status)
        }
        readGracePeriodIfRaised(after: message)
        applyProfileReply(message, waited: waited)
        if message is HomeScreenMirrorResponse { arrowAskedForReading = state.glucose?.measuredAt }
        if message is CurrentEGVGuiDataResponse, changed.contains(.glucose) {
            readArrowForNewReading()
            readSnapshotForNewReading()
        }
        settleRemoteClearTrial(after: message, now: uptime())
        if let kind = Self.statusKind(of: message) {
            alertKindsReadThisConnection.insert(kind)
            resumeLinkWaiters()
        }
    }

    /// Readings closer together than this are the same sensor reading (`PumpState.sameReadingSlack`).
    static let snapshotReadingSlack = PumpState.sameReadingSlack

    /// A Mobi's new reading drops the last one's arrow, and only the home-screen mirror has its own, so a mirror
    /// always follows it: with the essential reads, before the connection has held, as the number does, and again
    /// when the mirror asked for with this reading went out ahead of it. A mirror already waiting is moved up rather
    /// than sent twice. Once for each reading, and never among a dose's inputs, which it would hold up: the next tick
    /// after them asks. A t:slim's reading keeps the last arrow until its next mirror.
    func readArrowForNewReading() {
        let read = HomeScreenMirrorRequest()
        guard readPlan.notices == .mobi, readPlan.readsHomeScreenMirror, preparingDose == 0, state.link.isConnected,
            let glucose = state.glucose, glucose.source == .pump,
            arrowAskedForReading.map({
                abs($0.timeIntervalSince(glucose.measuredAt)) >= PumpState.sameReadingSlack
            }) ?? true,
            !isSuspected(read), !restingAfterNoAnswer(read, now: uptime())
        else { return }
        arrowAskedForReading = glucose.measuredAt
        let key = MessageKey(read)
        queue.removeAll { $0.continuation == nil && $0.priority > .essential && MessageKey($0.message) == key }
        if !isQueued(HomeScreenMirrorRequest.self) { enqueue([read], priority: .essential) }
    }

    /// A CGM read brought a reading newer than the one the calculator snapshot carries: the snapshot is read
    /// right after it, once per reading, so the two agree within seconds. The correction a remote is offered,
    /// and the dose the composer checks, come from the snapshot's reading; read only every minute, it would
    /// lag each new reading by up to that long. A repeat of the same reading, a snapshot already as new, a
    /// read already waiting or resting after the pump left it unanswered, and a bolus being delivered or
    /// followed (its dose already read the snapshot) ask nothing.
    private func readSnapshotForNewReading() {
        guard preparingDose == 0, let glucose = state.glucose, snapshotLagsReading() else { return }
        snapshotReadForReading = glucose.measuredAt
        let read = BolusCalcDataSnapshotRequest()
        guard !followingBolus, delivery == nil, !isQueued(BolusCalcDataSnapshotRequest.self),
            !restingAfterNoAnswer(read, now: uptime())
        else { return }
        enqueue([read], priority: isSuspected(read) ? .probe : .status)
    }

    /// The pump's CGM reading is newer, by more than the slack, than the one the calculator snapshot carries
    /// and than the one it was last read again for.
    func snapshotLagsReading() -> Bool {
        guard let glucose = state.glucose, glucose.source == .pump else { return false }
        let known = [state.bolusCalculator?.value.reading?.measuredAt, snapshotReadForReading].compactMap { $0 }
        return known.allSatisfy { glucose.measuredAt.timeIntervalSince($0) > Self.snapshotReadingSlack }
    }

    /// When CGM alert 32 (the G7 grace period ending) is raised, the CGM status is read for the time left.
    /// faBolus reads only form B, so where the capabilities name C the alert keeps its
    /// own text. Once per raising.
    private func readGracePeriodIfRaised(after message: any TandemMessages.Message) {
        guard let m = message as? CGMAlertStatusResponse else { return }
        guard m.notifications.contains(where: { $0.id == PumpAlertLists.graceEndingAlertId }) else {
            graceReadAsked = false
            return
        }
        let read = CgmStatusV2Request()
        // Asked, and lost: its last try went unanswered and nothing is waiting to ask it again.
        let lost = unanswered[MessageKey(read)] != nil && !isQueued(CgmStatusV2Request.self)
        guard !graceReadAsked || lost, connectionCapabilities?.gracePeriodStatusForm == .b,
            !restingAfterNoAnswer(read, now: uptime())
        else { return }
        graceReadAsked = true
        if !isQueued(CgmStatusV2Request.self) { enqueue([read], priority: isSuspected(read) ? .probe : .status) }
    }

    // MARK: - Link events

    func handle(_ event: LinkEvent) async {
        switch event {
        case .phase(let phase):
            await phaseChanged(phase)
        case .discovered(let id, let name, let model, let rssi):
            // The step a Mobi advertises, which the link keeps with the pump it listed.
            let step = await connection.pairingStep(of: id)
            emit(
                .pumpFound(
                    peripheralID: id, name: name, model: Self.model(model), rssi: rssi,
                    pairingStep: step))
        case .paired(let credentials):
            await paired(credentials)
        case .ready(let identity):
            await ready(identity)
        case .disconnected(let reason, _):
            disconnected(reason)
        case .connectionUnstable:
            emit(.connectionUnstable)
        case .connectionRestored:
            emit(.connectionRestored)
        case .supportMatrixChanged(let matrix):
            record.support = matrix
            saveRecord()
        case .unsolicited(let reply):
            if let frame = reply.message as? HistoryLogStreamResponse {
                historyFrame(frame)
            } else {
                controlStream(reply)
            }
        case .cancelledRequestAnswered:
            // The session never cancels a request it sent, so no answer can arrive for one.
            break
        case .qualifyingEvents(let events):
            qualifyingEvents(events)
        }
        tick()
    }

    /// A first JPAKE pairing succeeded. The derived secret is what every later connection authenticates
    /// with, so it is kept the moment the pump reports it, and with it the pairing it belongs to: the secret
    /// and the record are written together, so neither can name a pump the other doesn't. The serial is
    /// trusted on the first connection that reports it.
    private func paired(_ credentials: PairingCredentials) async {
        guard let pending = pendingPairing else { return }
        pendingPairing = nil
        do { try secrets.store(credentials) } catch {
            sessionLog.error("pairing secret not stored: \(String(describing: error), privacy: .public)")
            await abandonPairing()
            return
        }
        let support = await connection.support
        await clearLogbook()
        let watchIsToLetGo = record.watchIsToLetGo
        record = PumpSessionRecord(
            pairing: StoredPairing(
                peripheralID: pending.peripheralID, model: pending.model, scheme: .jpake,
                advertisedName: pending.advertisedName, pairedAt: clock()),
            support: support)
        record.watchIsToLetGo = watchIsToLetGo
        saveRecord()
    }

    private func phaseChanged(_ phase: LinkPhase) async {
        let link = Self.linkState(phase)
        if link != state.link {
            state.link = link
            emit(.linkChanged(link))
        }
        switch phase {
        case .failed(let failure):
            if await followWatchIfRefused() { return }
            emit(.linkFailed(Self.failure(failure)))
            // A pairing that failed leaves the pump that was paired before as it was: go back to it. So does
            // a pairing scan that found nothing.
            if pendingPairing != nil {
                pendingPairing = nil
                state.model = record.pairing?.model ?? .unknown
                await connectToStoredPairing()
                await pairingGivenUp()
            } else if case .pumpNotFound = failure {
                await connectToStoredPairing()
            }
        default:
            break
        }
    }

    private func ready(_ identity: TandemLink.PumpIdentity) async {
        followPhoneClock()
        let now = clock()
        let started = uptime()
        // Everything per connection is set before the first suspension, so a tick that runs meanwhile sees
        // this connection, not the last one.
        self.identity = identity
        refreshRemoteClear()
        connectedAt = started
        onceThisConnection = []
        alertKindsReadThisConnection = []
        unanswered = [:]
        profileReading.inFlight = nil
        profileReading.statusFull = false
        // Notices from before the drop say nothing about now: the edits they waited out are over.
        profileReading.quietUntil = nil
        // Each connection checks the active profile is still the one kept: notices raised while away are lost.
        profileReading.ask(.status, notBefore: started)
        profileSlotsConnected()
        emptySyncRetries = 0
        reconcileAttempts = 0
        nextReconcileAt = started
        nextTakeoverReadAt = started
        takeoverReads = 0
        for group in ReadGroup.allCases { due[group] = started }
        lastScheduled = [:]
        if let pending = pendingPairing {
            pendingPairing = nil
            var paired = PumpSessionRecord(
                pairing: StoredPairing(
                    peripheralID: pending.peripheralID, model: pending.model,
                    scheme: {
                        if case .legacy = pending.credentials { return .legacy }
                        return .jpake
                    }(),
                    advertisedName: pending.advertisedName, trustedSerial: identity.unit?.serialNumber,
                    pairedAt: now),
                support: await connection.support)
            if case .legacy = pending.credentials {
                do { try secrets.store(pending.credentials) } catch {
                    sessionLog.error("pairing code not stored: \(String(describing: error), privacy: .public)")
                    await abandonPairing()
                    return
                }
            }
            await clearLogbook()
            paired.watchIsToLetGo = record.watchIsToLetGo
            record = paired
            saveRecord()
            // A new pairing's record starts with no remote-clear trial, so its alerts are decided again.
            refreshRemoteClear()
        } else if var pairing = record.pairing, pairing.trustedSerial == nil, let serial = identity.unit?.serialNumber {
            pairing.trustedSerial = serial
            record.pairing = pairing
            saveRecord()
        }
        retriedRejectedPairing = false
        identityTrusted = Self.isTrusted(identity, pairing: record.pairing, support: currentSupport)
        if let serial = identity.unit?.serialNumber, let trusted = record.pairing?.trustedSerial, serial != trusted {
            // A different pump answers for this pairing: its readings aren't the user's pump, so the link
            // is closed rather than shown or dosed.
            sessionLog.error("pump serial changed under the pairing; closing the link")
            emit(.linkFailed(.identityMismatch))
            await connection.stop()
            return
        }
        if let model = record.pairing?.model { state.model = model }
        if let api = identity.apiVersion {
            state.apiVersion = Observed(
                PumpAPIVersion(major: api.major, minor: api.minor), measuredAt: now, receivedAt: now)
        }
        pumpClock = await handshakeClock()
        // The link read the clock as it connected: a clock write's unknown outcome is behind it.
        if pumpClock != nil { pumpClockUnsure = false }
        // The hold window is the identified model's, not the configuration's t:slim default.
        holdWindow = await connection.holdWindow
        emit(.identified(state.model))
        // Paired just now, with the watch still saying that it holds one.
        if !isWatchLed, holder != .phone { holderChanged() }
        resumeLinkWaiters()
    }

    /// The pump clock from the handshake's TimeSinceReset, which the link read before it was ready.
    private func handshakeClock() async -> (pumpTime: UInt32, at: Uptime)? {
        let (clockReading, linkNow) = await (connection.clockReading, connection.now)
        guard let clockReading else { return nil }
        return (clockReading.pumpTime, uptime().addingTimeInterval(-(linkNow - clockReading.receivedAt)))
    }

    private func disconnected(_ reason: DisconnectReason) {
        identity = nil
        bolusEndReread = nil
        lastPumpStatus = nil
        malfunctionCodeAskedFor = nil
        // `pendingMalfunctionsSince` stays: the wait for the lists keeps its time across a drop, so a real
        // malfunction held back can't stay hidden while the link is down.
        identityTrusted = false
        connectedAt = nil
        // An arrow the drop took with it is asked for again.
        if state.glucose?.value.trend == nil { arrowAskedForReading = nil }
        pendingTrial = nil
        graceReadAsked = false
        alertKindsReadThisConnection = []
        // A chain cut by the drop starts over on the next connection; nothing is held against the profile.
        if profileReading.inFlight != nil || profileReading.statusFull {
            profileReading.ask(.full, notBefore: uptime())
        }
        profileReading.inFlight = nil
        profileReading.statusFull = false
        failQueued()
        emit(.disconnected(Self.reason(reason)))
        deliveryLinkDropped()
        historyLinkDropped()
    }

    private func qualifyingEvents(_ events: QualifyingEvent) {
        let now = uptime()
        // The comms-suspended bit (19) pauses nothing, which is assumed right (ASSUMPTIONS #22).
        // Bit 31 says the pump revoked the bolus permission: a delivery it granted that hasn't queued
        // InitiateBolus stops there, sending nothing more.
        if events.contains(.bolusPermissionRevoked), var d = delivery, d.bolusId != nil, !d.initiateQueued {
            d.permissionRevoked = true
            delivery = d
        }
        // Before the link is ready nothing can be read; becoming ready reads everything.
        guard identity != nil else { return }
        // A resume the pump reports, whoever made it: the home screen's icon was from before it.
        if events.contains(.pumpResume) { deliveryChanged() }
        // What each bit names is read now, rather than waiting for its timed group.
        // The same filters as the timed reads: not one already waiting, not one resting after the pump left
        // it unanswered (each would hold the wire a whole deadline ahead of a cancel or a dose step), and no
        // routine bolus status while a followed bolus's own polls read it every second.
        for (read, priority) in NoticeReads.reads(for: events, plan: readPlan).map({
            (onThisPump($0.0, now: now), $0.1)
        })
        where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) })
            && !restingAfterNoAnswer(read, now: now) && !(pollingBolusStatus && read is CurrentBolusStatusRequest)
        {
            enqueue([read], priority: isSuspected(read) ? .probe : priority)
        }
        // A profile change also changes the settings group's basal and limits. The profile itself is read
        // whole once the edits go quiet; the active-segment bit (a profile switch, or perhaps only a segment
        // boundary) reads ProfileStatus alone, and the rest only when the active profile changed.
        if events.contains(.profileChange) {
            due[.settings] = now
            profileReading.askAfterEdit(now: now)
        }
        if events.contains(.activeProfileSegmentChange) { profileReading.ask(.status, notBefore: now) }
        if !events.isDisjoint(with: [.profileChange, .activeProfileSegmentChange]) { profileNoticeForSlots() }
        // And a history sync after a notice that may add to the pump's log, one at a time: a sync under way
        // reads the pump's log again before its next request, and one asked for after its last request runs
        // after it. The routine sync each minute picks up what no listed notice names.
        if !events.isDisjoint(with: NoticeReads.historyBits) { due[.history] = now }
    }

    // MARK: - Pairing

    /// Scans for pumps to pair with; each one found comes as `.pumpFound`.
    /// Looks for pumps in pairing mode. The scan closes the link to the paired pump; it comes back when
    /// the scan ends without a pairing (`endPairingScan`, or the scan timing out).
    ///
    /// Not while the watch holds the pump: it lets go first (`takeFromWatch`).
    public func scanForPairing() async {
        guard holder == .phone else { return }
        await connection.scanForPairing()
    }

    /// The user left pairing without pairing: a pairing under way is abandoned, and the link goes back
    /// to the pump paired before. Nothing changes once the scan has ended without one.
    public func endPairingScan() async {
        if pendingPairing != nil {
            pendingPairing = nil
            state.model = record.pairing?.model ?? .unknown
            await connection.stop()
            await connectToStoredPairing()
            await pairingGivenUp()
            return
        }
        guard case .scanning(forPairing: true) = await connection.phase else { return }
        await connectToStoredPairing()
    }

    public enum PairingRefusal: Error, Sendable, Equatable {
        /// The code is neither kind of pairing code the pump takes.
        case invalidCode
        /// The pump's name says it's a model this release identifies but doesn't pair with (a Mobi).
        case mobiNotSupported
        /// The pump's name doesn't name a model, so the app won't pair with it.
        case unknownModel
        /// Another pump would replace one with no screen of its own while a bolus only this app can stop or
        /// settle is on it (`bolusKeepsThePump`), and the user hasn't chosen to leave it.
        case bolusOnPairedPump
        /// An unpair is under way: a pairing made now would be forgotten with it.
        case unpairUnderWay
        /// The watch holds the pump, and lets go of it first (`takeFromWatch`).
        case watchHoldsPump
    }

    /// Pairs with a pump found by `scanForPairing`. The pairing is stored once the pump authenticates
    /// and identifies itself (`.identified`); a rejected code comes as `.linkFailed(.pairingRejected)`.
    ///
    /// Another pump never replaces one with no screen of its own while a bolus only this app can stop or settle
    /// is on it, as an unpair is refused then, unless `leavingUnsettledBolus`: the user was told that pump can't
    /// be reached and chose to leave it (the ledger keeps the bolus blocking). Pairing the same pump again (a new
    /// code) is always allowed: it is the pump that bolus is on.
    public func pair(
        peripheralID: UUID, advertisedName: String?, code: String, leavingUnsettledBolus: Bool = false
    ) async throws(PairingRefusal) {
        guard !writesUnderWay.contains(.unpair) else { throw .unpairUnderWay }
        guard holder == .phone else { throw .watchHoldsPump }
        if peripheralID != record.pairing?.peripheralID, !leavingUnsettledBolus, await bolusKeepsThePump() {
            throw .bolusOnPairedPump
        }
        let (model, credentials, linkModel) = try pairingTarget(advertisedName: advertisedName, code: code)
        pendingPairing = PendingPairing(
            peripheralID: peripheralID, model: model, advertisedName: advertisedName, credentials: credentials)
        state = freshState()
        state.model = model
        alertLists = PumpAlertLists()
        graceReadAsked = false
        basalParts = PumpBasalParts()
        await connection.connect(
            to: PumpTarget(peripheralID: peripheralID, model: linkModel, credentials: credentials),
            support: SupportMatrix())
    }

    /// What `pair` pairs with for this name and code, or why it refuses them.
    private func pairingTarget(
        advertisedName: String?, code: String
    ) throws(PairingRefusal) -> (
        model: faBolusCore.PumpModel, credentials: PairingCredentials, linkModel: TandemMessages.PumpModel
    ) {
        guard let credentials = PumpPairingCode.credentials(for: code) else { throw .invalidCode }
        let model = advertisedName.map(faBolusCore.PumpModel.init(advertisedName:)) ?? .unknown
        let capabilities = capabilities(model)
        guard capabilities.canConnect, let linkModel = Self.linkModel(model) else {
            throw model == .unknown ? .unknownModel : .mobiNotSupported
        }
        guard capabilities.pairingCodes.contains(PumpPairingCode.kind(of: credentials)) else { throw .invalidCode }
        return (model, credentials, linkModel)
    }

    /// Why `pair` would refuse this name and code, or nil, with nothing changed. Checked before a paired pump is
    /// unpaired to make way for another: a code the new pump can't take mustn't leave the user with neither.
    public func pairingRefusal(advertisedName: String?, code: String) -> PairingRefusal? {
        do throws(PairingRefusal) {
            _ = try pairingTarget(advertisedName: advertisedName, code: code)
            return nil
        } catch {
            return error
        }
    }

    /// Opens the link to the paired pump again, after a pairing scan closed it, and waits up to `wait` for it to
    /// connect and identify: a pump that is told to unpair (DisconnectPump) can only be told over that link before
    /// another pump is paired in its place. A pairing under way is abandoned first, as `endPairingScan` does.
    ///
    /// Says what this connection read (`bolusOnPump`): until that read, the session knows of no bolus started
    /// outside faBolus, so the unpair button's check, made on a link that has been reading, isn't
    /// enough here. Past `wait` the link is left trying.
    public func reconnectToPairedPump(waitingUpTo wait: TimeInterval) async -> ReconnectReading {
        guard record.pairing != nil, !stopped else { return .notRead }
        if !pairedPumpUp {
            if pendingPairing != nil {
                pendingPairing = nil
                state.model = record.pairing?.model ?? .unknown
                await connection.stop()
            }
            // A link already reconnecting to the paired pump is left to it; a scan, or a link stopped or
            // failed, is pointed back at the paired pump. `stop()` may have run during the awaits: then nothing
            // opens the link again.
            let phase = await connection.phase
            guard !stopped else { return .notRead }
            switch phase {
            case .scanning(forPairing: true), .idle, .failed: await connectToStoredPairing()
            default: break
            }
        }
        let deadline = uptime().addingTimeInterval(wait)
        // Checked after the last await, so no wait starts that only a ticker `stop()` cancelled would end.
        if !pairedPumpUp, !stopped, uptime() < deadline {
            await withCheckedContinuation { reconnectWaiters.append((deadline, $0)) }
        }
        guard pairedPumpUp else { return .notRead }
        switch await bolusOnPump() {
        case false?: return .runsNoBolus
        case true?: return .runsBolus
        case nil: return .notRead
        }
    }

    /// What reconnecting the paired pump found (`reconnectToPairedPump`), before it is told to unpair.
    public enum ReconnectReading: Sendable, Equatable {
        /// Up, and this connection read that it runs no bolus: it may be told.
        case runsNoBolus
        /// This connection read a bolus running on it, an extended bolus's later part included: it isn't let go.
        case runsBolus
        /// Not back in time, stopped, or a read didn't come back: nothing is known of a bolus on it.
        case notRead
    }

    /// Connected and identified on this connection, so a signed write can go.
    var pairedPumpUp: Bool { state.link.isConnected && identity != nil }

    /// Lets the waits for the paired pump's link go once it is up or their deadline has passed (`all`: the
    /// session is stopping).
    func resumeReconnectWaiters(all: Bool = false) {
        guard !reconnectWaiters.isEmpty else { return }
        let now = uptime()
        let goes = all || pairedPumpUp
        let go = reconnectWaiters.filter { goes || now >= $0.deadline }
        reconnectWaiters.removeAll { goes || now >= $0.deadline }
        for waiter in go { waiter.continuation.resume() }
    }

    /// Reaches the pump through the watch from now on. The watch has paired with it, which ended this phone's own
    /// pairing, so what's left of that goes; the ledger and, for the same pump, the logbook stay.
    /// - Parameter serial: the pump's, as far as the watch knows it. Another pump's is refused once it says so.
    public func reachThroughWatch(model: faBolusCore.PumpModel, serial: UInt32?) async {
        guard watchLink != nil else { return }
        pendingPairing = nil
        await goThroughWatch(true)
        let isSamePump = serial != nil && serial == record.pairing?.trustedSerial
        if !isSamePump { await clearLogbook() }
        do { try secrets.clear() } catch {
            sessionLog.error("pairing secret not removed: \(String(describing: error), privacy: .public)")
        }
        let pairing = StoredPairing(
            peripheralID: StoredPairing.watchedPumpID, model: model, scheme: .watch, advertisedName: nil,
            trustedSerial: serial, pairedAt: clock())
        if isSamePump { record.pairing = pairing } else { record = PumpSessionRecord(pairing: pairing) }
        // The pump is the watch's by the user's own choice now, whatever they chose before.
        record.watchIsToLetGo = false
        saveRecord()
        identity = nil
        identityTrusted = false
        state = freshState()
        state.model = model
        alertLists = PumpAlertLists()
        graceReadAsked = false
        basalParts = PumpBasalParts()
        pumpClock = nil
        emit(.linkChanged(.disconnected))
        holderChanged()
        await connectToStoredPairing()
    }

    /// Forgets the pump: closes the link and removes the pairing, its secret, the support evidence,
    /// history coverage and the logbook. The ledger is kept: an unknown outcome stays blocking until the
    /// user confirms on the pump, because the forgotten pump's history can no longer settle it.
    public func forgetPairing() async {
        pendingPairing = nil
        // Before anything of the watch's is forgotten: whoever pairs here next takes the pump from it.
        if isWatchLed { await tookPump() }
        await connection.stop()
        await goThroughWatch(false)
        // Under the history lock, so a page being saved now can't write the forgotten pump's coverage or
        // events after they're gone.
        await acquireHistory()
        do { try secrets.clear() } catch {
            sessionLog.error("pairing secret not removed: \(String(describing: error), privacy: .public)")
        }
        record = PumpSessionRecord()
        saveRecord()
        state = freshState()
        alertLists = PumpAlertLists()
        graceReadAsked = false
        basalParts = PumpBasalParts()
        pumpClock = nil
        await dropLogbook()
        releaseHistory()
        historySync = .idle(lastSynced: nil)
        emit(.linkChanged(.disconnected))
        emit(.readingsChanged(Set(PumpState.Reading.allCases), state))
    }

    /// A new pairing whose secret couldn't be stored can't be reconnected later, so it isn't kept: the
    /// link goes back to the pump paired before, and the user is told the pairing didn't take.
    private func abandonPairing() async {
        record = store.load() ?? PumpSessionRecord()
        state.model = record.pairing?.model ?? .unknown
        identity = nil
        identityTrusted = false
        emit(.linkFailed(.pairingRejected))
        await connection.stop()
        await connectToStoredPairing()
        await pairingGivenUp()
    }

    #if DEBUG
    /// DEBUG builds only: drops the link and connects again to the stored pairing. No pump message.
    public func forceDisconnect() async {
        await connection.stop()
        await connectToStoredPairing()
    }
    #endif

    /// Connects to the stored pairing when it is a model this build connects to. The link is told the model
    /// the pairing was made with.
    private func connectToStoredPairing() async {
        guard let pairing = record.pairing, let credentials = secrets.credentials(for: pairing.scheme) else { return }
        guard capabilities(pairing.model).canConnect, let linkModel = Self.linkModel(pairing.model) else { return }
        await goThroughWatch(pairing.scheme == .watch)
        if isWatchLed, watchLink == nil { return }
        await connection.connect(
            to: PumpTarget(peripheralID: pairing.peripheralID, model: linkModel, credentials: credentials),
            support: record.support)
    }

    /// What the app does with the pump on this connection: the paired model at the API version this
    /// connection reported, or `nil` while none is ready. The read plan follows it; the version comes from
    /// the connection itself, not the last one, so a read queued while `ready` is still running asks the
    /// right form.
    var connectionCapabilities: PumpCapabilities? {
        guard let identity else { return nil }
        return PumpCapabilities.derive(
            model: state.model,
            apiVersion: identity.apiVersion.map { PumpAPIVersion(major: $0.major, minor: $0.minor) },
            features: state.features?.value ?? [], support: currentSupport)
    }

    /// What the app does with a `model` pump before its API version is known, in this session's support.
    func capabilities(_ model: faBolusCore.PumpModel) -> PumpCapabilities {
        PumpCapabilities.derive(model: model, apiVersion: nil, features: [], support: currentSupport)
    }

    /// This session's support, for the way the pump is reached now.
    var currentSupport: PumpSupport {
        var support = support
        support.isThroughWatch = holder != .phone
        if case .watch(.some) = holder { support.watchGivesBoluses = true }
        return support
    }

    /// An empty state that applies this session's support.
    func freshState() -> PumpState { PumpState(support: currentSupport) }

    /// The link's configuration for a build that connects to `support`'s models: TandemKit's defaults, with the
    /// models it may connect to taken from the same value the session's gates read, so turning a model on is
    /// one change (`PumpSupport.thisBuild`).
    public static func linkConfiguration(for support: PumpSupport) -> LinkConfiguration {
        var config = LinkConfiguration()
        config.supportedModels = Set(support.connects.compactMap(linkModel))
        #if DEBUG
        // The Debug menu's overrides, from the same value the session's gates read, so the link and faBolus agree.
        if support.mobiAPIWindowOverride != nil, var mobi = config.policies[.mobi] {
            mobi.apiWindow = support.mobiAPIWindow.map { window in
                let lower = ApiVersion(major: window.lowerBound.major, minor: window.lowerBound.minor)
                let upper = ApiVersion(major: window.upperBound.major, minor: window.upperBound.minor)
                return lower..<upper
            }
            config.policies[.mobi] = mobi
        }
        config.allowsDeveloperWrites = support.allowsDeveloperWrites
        #endif
        return config
    }

    // MARK: - Mapping the link's vocabulary

    static func model(_ model: TandemMessages.PumpModel?) -> faBolusCore.PumpModel {
        switch model {
        case .tslim: return .tslimX2
        case .mobi: return .mobi
        case nil: return .unknown
        }
    }

    /// The link's name for a model, or `nil` for one it has none for.
    static func linkModel(_ model: faBolusCore.PumpModel) -> TandemMessages.PumpModel? {
        switch model {
        case .tslimX2: return .tslim
        case .mobi: return .mobi
        case .unknown: return nil
        }
    }

    static func linkState(_ phase: LinkPhase) -> PumpLinkState {
        switch phase {
        case .idle, .failed, .waitingForBluetooth, .backingOff: return .disconnected
        case .scanning: return .scanning
        case .connecting, .discovering: return .connecting
        case .authenticating, .handshaking: return .authenticating
        case .ready: return .connected
        }
    }

    static func reason(_ reason: DisconnectReason) -> PumpDisconnectReason {
        switch reason {
        case .requested: return .requested
        case .bluetoothUnavailable: return .bluetoothUnavailable
        case .linkLost(let error): return .linkLost(code: error?.code)
        case .afterUnsupportedRequest(let key, _): return .afterUnsupportedRequest(opcode: Int(key.opCode))
        case .authenticationFailed: return .authenticationFailed
        case .afterErrorReply, .establishmentTimedOut, .setupFailed, .handshakeFailed, .servicesInvalidated,
            .subscriptionLost, .identityRejected:
            return .linkLost(code: nil)
        }
    }

    static func failure(_ failure: LinkFailure) -> PumpLinkFailure {
        switch failure {
        case .authenticationRejected: return .pairingRejected
        case .unsupportedModel(let model): return .unsupportedModel(Self.model(model))
        case .identityMismatch: return .identityMismatch
        case .pumpNotFound: return .pumpNotFound
        case .pairingDropped: return .pairingDropped
        case .modelNumberMismatch(let model, _): return .modelNumberMismatch(Self.model(model))
        case .unsupportedAPI(let model, let api):
            return .unsupportedAPI(Self.model(model), api.map { PumpAPIVersion(major: $0.major, minor: $0.minor) })
        case .pairingSchemeNotAllowed(let model): return .pairingSchemeNotAllowed(Self.model(model))
        }
    }

    /// A connection is trusted only for a model this build connects to, that identified itself as the model
    /// the pairing was made with, at an API version the model takes, with the serial the pairing trusts.
    /// Until then nothing that could deliver is sent, and delivery also needs the model to take a dose. A Mobi
    /// also needs its version known: one outside the API window is never sent the writes that need trust but
    /// no dose (the clock, acknowledgements, stopping insulin, the cartridge), and an unknown version could be.
    static func isTrusted(
        _ identity: TandemLink.PumpIdentity, pairing: StoredPairing?, support: PumpSupport = .thisBuild
    ) -> Bool {
        guard let pairing, let serial = identity.unit?.serialNumber, model(identity.model) == pairing.model else {
            return false
        }
        let api = identity.apiVersion.map { PumpAPIVersion(major: $0.major, minor: $0.minor) }
        guard PumpCapabilities.derive(model: pairing.model, apiVersion: api, features: [], support: support).canConnect
        else {
            return false
        }
        if pairing.model == .mobi, api.map(PumpCapabilities.mobiAPIWindow.contains) != true { return false }
        return pairing.trustedSerial == serial
    }
}
