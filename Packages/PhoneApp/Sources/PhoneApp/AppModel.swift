import Alerts
import DexcomG6
import Foundation
import GlucoseSources
import HueLights
import NightscoutUpload
import HistoryStore
import Observation
import PumpSession
import RemoteHost
import TandemBLE
import WatchLink
import StatusContent
import faBolusCore

/// The app's state, which the views read. It holds no pump logic: the pump session, the ledger, the alert
/// pipeline, the backup CGM source and the watch host decide everything, and this mirrors what they report
/// and passes the user's actions on. It is built at launch, before any view, and runs the same whether or
/// not a view is on screen (a background relaunch has none).
@Observable @MainActor
public final class AppModel {
    /// The pump owns this restore identifier; any other central uses its own (one per central per process).
    public static let pumpRestoreIdentifier = "com.fabolus.app.pump"
    /// The app keeps a day of history, and more while it's uploaded (`historyRetention`).
    static let shortestHistory: TimeInterval = 24 * 3600
    static let chartSpan: TimeInterval = 24 * 3600

    public let settings: AppSettings
    /// The Hue lights. Informational only: told what the phone shows, never waited on.
    public let hueLights: HueLightsModel
    /// The copy of the pump's records on the user's Nightscout site. Told when there may be something to send, and
    /// never waited on.
    public let nightscout: NightscoutModel
    /// The backups faBolus makes by itself.
    public let automaticBackup: AutomaticBackup
    /// The first-launch wipe ran in this process.
    public let wipedOnLaunch: Bool
    public let isMock: Bool

    @ObservationIgnored let environment: AppEnvironment
    @ObservationIgnored let session: PumpSession
    @ObservationIgnored let ledger: DurableBolusLedger
    @ObservationIgnored let alerts: AlertCoordinator
    @ObservationIgnored let historyStore: GlucoseHistoryStore?
    /// The pump's history can be saved on this phone.
    public var keepsHistory: Bool { historyStore != nil }
    /// `nil` when this phone has nowhere to keep files.
    @ObservationIgnored let pumpLog: PumpLogFile?
    /// What the pump sends for a fill of the Nightscout site, until that is done.
    @ObservationIgnored let fillLog: PumpLogFile?
    @ObservationIgnored let fillFolder: URL?
    /// Where a file made to be shared is until the next one, or the next launch: another app may still be reading it when
    /// its share sheet closes.
    @ObservationIgnored let pumpExports: URL
    /// The pump's settings are being read for the upload.
    @ObservationIgnored var readingSettingsForUpload = false
    /// When, by `uptime`, a read of them that failed is tried again.
    @ObservationIgnored var nextSettingsRead = -Double.infinity
    /// A backup is being made.
    @ObservationIgnored var backingUp = false
    /// When, by `uptime`, a read of the pump for one that failed is tried again.
    @ObservationIgnored var nextBackupRead = -Double.infinity
    @ObservationIgnored let connection: PumpConnection
    @ObservationIgnored let diagnosticsHistory: DiagnosticsHistory
    @ObservationIgnored let events: EventLog
    /// What the history sync under way has saved.
    @ObservationIgnored let historyTally: HistoryTally
    /// When the link that is up now came up.
    @ObservationIgnored var pumpConnectedAt: Date?
    @ObservationIgnored var backupSource: (any GlucoseSource)?
    @ObservationIgnored var backupTask: Task<Void, Never>?
    /// The backup-source switch under way, so switches run one at a time.
    @ObservationIgnored var backupSwitch: Task<Void, Never>?
    @ObservationIgnored var tasks: [Task<Void, Never>] = []
    /// The remotes this build can answer, made at launch (`startRemotes`).
    @ObservationIgnored let remoteTransports: [(peer: RemotePeer, transport: any WatchTransport)]
    @ObservationIgnored var remotes: [ConnectedRemote] = []
    @ObservationIgnored var lastAppliedFreshness: FreshnessThresholds?
    @ObservationIgnored var lastWidgetReload: (snapshot: StatusSnapshot, at: Date)?
    /// What the controls were last given, and what iOS last drew of it (`publishControls`).
    @ObservationIgnored var savedControls: ControlsState?
    @ObservationIgnored var shownControls: [ControlsState.Shown]?
    /// The snapshot the last process published, kept until this one first reads the pump (`carrying`).
    @ObservationIgnored var carriedSnapshot: StatusSnapshot?
    /// When this process's launch began (`isAwaitingFirstPumpRead`).
    @ObservationIgnored var launchStartedAt: Date?
    @ObservationIgnored var lastLiveActivityUpdate: (content: LiveActivityContent, at: Date)?
    @ObservationIgnored var liveActivityFlowStorage: LiveActivityFlow?
    /// The freshness change being applied, so changes reach the session and the alerts in order.
    @ObservationIgnored var freshnessTask: Task<Void, Never>?
    @ObservationIgnored var liveGlucose: [GlucoseReading] = []
    /// Whether the app is in the foreground: launch's guess until the first scene change, which can arrive
    /// while launch is still running and wins over it.
    @ObservationIgnored var sceneActive: Bool?
    /// The bedtime check's state, saved with the settings.
    @ObservationIgnored var bedtimePlanner: BedtimePlanner
    /// The bedtime notices and quiet mode, handed to the alerts in order.
    @ObservationIgnored let toAlerts = OrderedHandOff()
    @ObservationIgnored var bedtimeToldAlerts = false
    /// Exercise and Sleep following a Focus: what faBolus started and what still waits, saved with the settings.
    public internal(set) var controlIQFocusPlanner: ControlIQFocusPlanner
    /// When iOS last told this process which Focus is on (`NightFocus.read`, or a change); nil until it has.
    @ObservationIgnored var focusFilterReadAt: Date?
    /// Reads the Focus filter iOS has applied now and saves it, true when iOS answered. Set by the app target,
    /// where the filter lives.
    @ObservationIgnored public var readFocusFilter: (@Sendable () async -> Bool)?
    /// When the filter was last asked for, so a start waiting for it doesn't ask on every update.
    @ObservationIgnored var focusFilterAskedAt: Date?
    /// The user has been told iOS gave no answer, since it last did.
    @ObservationIgnored var focusFilterUnansweredTold = false
    /// The look again for when a waiting stop's overdue check falls due, and that time.
    @ObservationIgnored var controlIQFocusOverdueCheck: Task<Void, Never>?
    @ObservationIgnored var controlIQFocusOverdueCheckAt: Date?
    /// The notices last handed to the alerts to hold for waiting stops and for the pump's sounds waiting to go back;
    /// nil until this process has handed any.
    @ObservationIgnored var focusHeldNotices: [ScheduledNotice]?
    /// A Shortcuts action for Exercise or Sleep is deciding or sending: the next waits for it.
    @ObservationIgnored var controlIQShortcutRunning = false
    /// The Exercise or Sleep a Shortcut started, until a later report shows it ended; saved with the settings.
    public internal(set) var controlIQShortcutStarted: ControlIQShortcutStart? = nil
    /// The pump's sounds following a Focus: what they were before it and what still waits, saved with the settings.
    public internal(set) var pumpSoundsFocusPlanner: PumpSoundsFocusPlanner
    /// A Shortcuts action for the pump's sounds is deciding or sending: the next waits for it.
    @ObservationIgnored var pumpSoundsShortcutRunning = false
    /// What the Debug menu's sound test asks of the pump's sounds while it runs, ahead of a Focus.
    @ObservationIgnored var pumpSoundTestAsk: PumpSoundsAsk?
    /// When that test began.
    @ObservationIgnored var pumpSoundTestStartedAt: Date?
    /// How the last write of the sounds went while a test ran.
    @ObservationIgnored var pumpSoundTestOutcome: PumpSoundsAutomationOutcome?
    /// Where the Debug menu's sound test is.
    public internal(set) var pumpSoundTestStep = PumpSoundTestStep.idle
    /// The look again for when putting the sounds back falls overdue, and that time.
    @ObservationIgnored var pumpSoundsOverdueCheck: Task<Void, Never>?
    @ObservationIgnored var pumpSoundsOverdueCheckAt: Date?
    /// The pump battery readings recorded, for the bedtime check's drain.
    @ObservationIgnored var batteryLog: [BatterySample]
    /// The quiet mode the alerts were last told.
    @ObservationIgnored var toldQuiet: ToldQuiet?
    /// Last night's delivery for the bedtime check, kept for a quarter hour: a report shown is checked again
    /// on every reading all night.
    @ObservationIgnored var bedtimeHistory: (key: Int, wake: Date, changes: [DeliveryChange], boluses: [BolusMarker])?

    // MARK: What the views show

    /// What is kept beside the backups, a backup's pump settings that wait for a pump among it.
    var backupKeeping: BackupKeeping
    /// Settings from a backup are being written to the pump.
    public internal(set) var restoringPump = false

    /// The Focus that is on asks for quiet mode, as its filter last said.
    public internal(set) var focusAsksForQuiet = false

    /// The pump as the session reports it.
    public internal(set) var pump = PumpState()
    /// The pump with glucose from the backup source while the pump's own is stale or missing.
    public internal(set) var display = PumpState()
    public internal(set) var glucoseProvenance: GlucoseProvenance = .pump
    public internal(set) var backup: GlucoseSourceState?
    public internal(set) var backupSourceID: String?
    public internal(set) var pairing: StoredPairing?
    /// The paired pump is being let go for another (`pair`): a second pairing meanwhile is refused.
    var lettingGoOfPump = false
    /// Why the link stopped trying by itself, until it connects again.
    public internal(set) var linkFailure: PumpLinkFailure?
    public internal(set) var lastDisconnect: PumpDisconnectReason?
    public internal(set) var connectionUnstable = false
    /// The last temp rate write sent from the phone: until it is answered and a read after it settles what the
    /// pump runs, no other goes.
    public internal(set) var tempBasalWrite: TempBasalWrite?
    /// The last Exercise, Sleep or sleep schedule write sent from the phone: until it is answered and a read after
    /// it settles what the pump has, no other goes.
    public internal(set) var controlIQWrite: ControlIQWrite?
    public internal(set) var alertSnapshot: AlertSnapshot?
    /// The logbook, newest first.
    public internal(set) var logbook: [HistoryEvent] = []
    public internal(set) var historySync: HistorySyncState = .idle(lastSynced: nil)
    /// The chart's glucose over the last day, oldest first: pump history, live readings and the backup's.
    public internal(set) var glucoseHistory: [GlucoseReading] = []
    public internal(set) var bolusMarkers: [BolusMarker] = []
    /// The pump's basal rate changes, suspends and resumes over the chart's day, for its basal line.
    public internal(set) var deliveryChanges: [DeliveryChange] = []
    public internal(set) var iobHistory: [IOBSample] = []
    public internal(set) var bolusBlock: BolusBlock?
    /// An extended bolus is being delivered: the review offers no second one and says a bolus goes alongside it.
    public internal(set) var extendedBolusRunning = false
    /// The boluses the user may cancel one by one, oldest first (`refreshBolusBlock`). With two (a bolus all now
    /// during an extended bolus's later part), each gets its own cancel, named for its bolus.
    public internal(set) var cancellableBoluses: [CancellableBolus] = []
    /// Whether the alerts were last told the bolus record can't be read (`refreshBolusBlock`); `nil` until
    /// they're first told.
    @ObservationIgnored var alertsToldLedgerUnreadable: Bool?
    /// The newest bolus outcome this process saw, for the bolus banner.
    public internal(set) var latestOutcome: BolusStatus?
    public internal(set) var lastDismiss: (alert: PumpAlert, outcome: DismissOutcome)?
    /// The pumps a pairing scan found, strongest signal first (Mobi's order).
    public internal(set) var pumpsFound: [FoundPump] = []
    /// Each found pump's last reported signal, which orders `pumpsFound`.
    var pumpSignal: [UUID: Int] = [:]
    /// Each remote's link, for its settings page and the diagnostics export.
    public internal(set) var remoteLinks: [RemotePeer: WatchLinkState] = [:]
    public var watch: WatchLinkState? { remoteLinks[.watch] }
    public internal(set) var freshness: FreshnessThresholds
    public internal(set) var started = false
    /// The launch has loaded what was saved (the pairing, the logbook): screens may judge from it.
    public internal(set) var launched = false
    /// Bumped when the recall acknowledgement is saved, so the views reading `recallWarning` update.
    var recallAcknowledgement = 0
    /// The malfunctions whose full-screen message the user closed in this process (`malfunctionScreen`).
    var closedMalfunctionScreens: Set<String> = []
    /// How each malfunction's acknowledgement to the pump last went, by its alert identifier.
    public internal(set) var malfunctionAcknowledgements: [String: DismissOutcome] = [:]
    /// How the phone's last clear of each pump alert went (the Alerts tab's Clear or Dismiss, the full-screen
    /// alarm's Acknowledge), by its alert identifier, for its Alerts row (`alertClearMessage`).
    public internal(set) var alertClearOutcomes: [String: DismissOutcome] = [:]
    /// The pump alerts the phone is sending a clear of now, by alert identifier (`alertClearUnderWay`).
    public internal(set) var alertClearsUnderWay: Set<String> = []
    /// The pump took a Find My Pump less than 10 s ago: the button is locked.
    public internal(set) var findMyPumpLocked = false
    /// A Find My Pump press is waiting for the pump's answer.
    public internal(set) var findMyPumpSending = false
    /// How many times the pump's connection has gone. A screen that isn't drawn while it is away sees the pump
    /// connected before and after, so one that must know compares this.
    public private(set) var pumpLinkLosses = 0
    /// What the pump has reported since the cartridge screen last started a step, oldest first.
    public internal(set) var cartridgeProgress: [CartridgeProgress] = []
    /// Why the cartridge screen's last step didn't go; nil when it did or only its answer is missing.
    public internal(set) var cartridgeStepProblem: CartridgeStepProblem?
    /// What the last Find My Pump press got from the pump, for the line under its button.
    public internal(set) var findMyPumpResult: PumpWriteOutcome?
    /// A Dexcom write to the pump is waiting for its answer: the Dexcom buttons are off, wherever they are shown.
    public internal(set) var dexcomWriteUnderWay = false
    /// The sensor types the pump's Dexcom feature set offers, from its last read; nil until it comes back whole.
    public internal(set) var pumpDexcomSensorChoices: [CGMSensorChoice]?
    /// The G7 pairing code the pump holds, from its last CGM info read; nil when it holds none, or that read didn't
    /// come back with one.
    public internal(set) var pumpStoredG7PairingCode: String?
    /// A restart or cartridge step is waiting for the pump's answer: their buttons are off, wherever shown. A stop
    /// never is.
    public internal(set) var therapyWriteUnderWay = false
    /// When the last Dexcom write whose answer didn't come ended: the buttons stay off until the pump's sensor
    /// status is read after it.
    var dexcomUnconfirmedAt: Date?
    /// When a max bolus or basal limit write the pump took, refused or left unanswered ended with no read after it:
    /// what was read before it may not be what the pump has, so it counts as not read until a later read.
    var maxBolusUnreadSince: Date?
    var basalLimitUnreadSince: Date?
    /// The pump's version as its information screen last read it; nil until read, and after the pump is forgotten.
    public internal(set) var pumpVersionInfo: PumpVersionInfo?
    /// The information screen's read is out.
    public internal(set) var pumpVersionReading = false
    /// Its last read didn't come back: what shows is from an earlier one.
    public internal(set) var pumpVersionReadFailed = false
    /// The pairing sheet is up, wherever it was opened: a note about the pump waits for it to close.
    public var pairingSheetUp = false
    /// Set by a widget or Live Activity link to the bolus screen; the tab view clears it.
    public var openBolusRequested = false
    /// A food entry for the bolus screen to take once (the missed-meal alert's estimate, with pre-fill on).
    public internal(set) var bolusPrefill: BolusPrefill?
    @ObservationIgnored var bolusPrefillUntil: Date?
    /// What the missed-meal check is doing, for its setting.
    public internal(set) var missedMealState: MissedMealState = .off
    /// When pump history last finished syncing, kept through a sync under way.
    public internal(set) var lastHistorySyncedAt: Date?

    /// A bolus the pump may still be delivering, with the bolus ID a cancel names.
    public struct CancellableBolus: Sendable, Equatable, Identifiable {
        public let key: RemoteBolusLedger.Key
        public let bolusId: Int
        public let shape: DoseRequest.Shape
        public var id: Int { bolusId }

        /// What its cancel button says, naming the bolus it stops.
        public var cancelLabel: String {
            switch shape {
            case .now(let units): return "Cancel the \(formatUnits(units)) bolus"
            case .extended(_, let later, let duration):
                return "Cancel the extended bolus (\(formatUnits(later)) over \(formatDuration(duration)))"
            }
        }
    }

    public struct BolusStatus: Sendable, Equatable {
        public let key: RemoteBolusLedger.Key
        public let outcome: BolusOutcome
        public let requestedUnits: Double?
        public let at: Date
    }

    public struct FoundPump: Sendable, Hashable, Identifiable {
        public let peripheralID: UUID
        public let name: String?
        public let model: PumpModel
        /// The pairing step it last advertised (a Mobi's), when the link passes it on.
        public var pairingStep: PumpPairingStep?
        public var id: UUID { peripheralID }

        public init(peripheralID: UUID, name: String?, model: PumpModel, pairingStep: PumpPairingStep? = nil) {
            self.peripheralID = peripheralID
            self.name = name
            self.model = model
            self.pairingStep = pairingStep
        }
    }

    /// Builds everything in launch order, after the first-launch wipe. Nothing talks to the pump until
    /// `launch`.
    public init(environment: AppEnvironment) {
        self.environment = environment
        // Before anything reads a file or a setting, so nothing of the old app's is read.
        wipedOnLaunch = environment.wipe?.runIfNeeded() ?? false
        isMock = environment.isMock
        settings = AppSettings(defaults: environment.settingsDefaults)
        hueLights = HueLightsModel(
            store: HueStore(defaults: environment.settingsDefaults, secrets: environment.hueSecrets),
            focusDefaults: environment.settingsDefaults,
            disabled: environment.isMock, clock: environment.clock)
        let events = EventLog(directory: environment.dataDirectory, clock: environment.clock)
        self.events = events
        if environment.takesAppErrors {
            AppErrors.deliver { entry in
                Task { @MainActor in events.add(.error, entry.text, routine: true) }
            }
        }
        nightscout = NightscoutModel(
            store: NightscoutStore(defaults: environment.settingsDefaults, secrets: environment.nightscoutSecrets),
            ledger: environment.dataDirectory.map {
                SentLedgerFile(url: $0.appendingPathComponent("nightscout-sent.json"))
            }, makeAPI: environment.makeNightscoutAPI, backgroundTime: environment.nightscoutBackgroundTime,
            disabled: environment.isMock, timeZone: environment.sessionConfiguration.timeZone, clock: environment.clock,
            uptime: environment.uptime, log: { events.add(.nightscout, $0) })
        automaticBackup = AutomaticBackup(
            defaults: environment.settingsDefaults, secrets: environment.backupSecrets,
            iCloudFolder: environment.iCloudFolder, clock: environment.clock)
        backupKeeping = .load(environment.dataDirectory?.appendingPathComponent(Self.backupKeepingName))
        let watch = environment.makeWatchTransport().map { [(peer: RemotePeer.watch, transport: $0)] } ?? []
        let macs = environment.makeMacTransports().enumerated().map {
            (peer: RemotePeer.mac($0.offset), transport: $0.element)
        }
        let appleWatch =
            environment.makeAppleWatchTransport().map { [(peer: RemotePeer.appleWatch, transport: $0)] } ?? []
        remoteTransports = watch + macs + appleWatch
        freshness = settings.freshness
        bedtimePlanner = Self.loadBedtimePlanner(environment.settingsDefaults)
        controlIQFocusPlanner = Self.loadControlIQFocusPlanner(environment.settingsDefaults)
        pumpSoundsFocusPlanner = Self.loadPumpSoundsFocusPlanner(environment.settingsDefaults)
        controlIQShortcutStarted = Self.loadControlIQShortcutStart(environment.settingsDefaults)
        batteryLog = Self.loadBatteryLog(environment.settingsDefaults)
        focusAsksForQuiet = NightFocus.saved(environment.settingsDefaults).quietAlerts
        let clock = environment.clock
        let sessionClock = SessionClock(now: clock, uptime: environment.uptime)
        let directory = environment.dataDirectory
        ledger = Self.makeLedger(directory: directory, clock: sessionClock)
        do {
            historyStore =
                try environment.historyStoreURL.map { try GlucoseHistoryStore(url: $0) }
                ?? GlucoseHistoryStore(inMemory: environment.historyInMemory)
        } catch {
            AppErrors.note("history store unavailable", error)
            historyStore = nil
        }
        #if DEBUG
        var sessionConfiguration = environment.sessionConfiguration
        DebugOverrides(defaults: environment.settingsDefaults).apply(to: &sessionConfiguration)
        #else
        let sessionConfiguration = environment.sessionConfiguration
        #endif
        connection = environment.makeConnection(sessionConfiguration.support)
        diagnosticsHistory = DiagnosticsHistory(
            directory: directory, build: "\(Self.appVersion) \(environment.appRevision)", now: environment.clock())
        let sessionStore: any PumpSessionPersisting =
            directory.map { FilePumpSessionStore(url: $0.appendingPathComponent("pump-session.json")) }
            ?? MemoryPumpSessionStore()
        let pumpLog = directory.map { PumpLogFile(folder: $0.appendingPathComponent(Self.pumpLogFolder)) }
        self.pumpLog = pumpLog
        let fillFolder = directory?.appendingPathComponent(Self.fillFolderName)
        self.fillFolder = fillFolder
        let fillLog = fillFolder.map { PumpLogFile(folder: $0) }
        self.fillLog = fillLog
        pumpExports = (directory ?? FileManager.default.temporaryDirectory).appendingPathComponent("pump-exports")
        let kept = settings
        let tally = HistoryTally()
        historyTally = tally
        let historySink = historyStore.map {
            HistoryStoreSink(store: $0, readBack: fillLog, saved: { await tally.add($0) }) { records, pump in
                await AppModel.keepPumpLog(records, pump: pump, in: pumpLog, settings: kept)
            }
        }
        session = PumpSession(
            connection: connection, ledger: ledger, store: sessionStore, secrets: environment.pairingSecrets,
            historySink: historySink, freshness: settings.freshness,
            configuration: sessionConfiguration, clock: sessionClock)
        let alertDirectory = directory ?? FileManager.default.temporaryDirectory
        alerts = AlertCoordinator(
            store: FileAlertStore(directory: alertDirectory), scheduler: environment.notifications, ledger: ledger,
            tickInterval: environment.runsTimers ? 30 : nil, clock: clock, uptime: environment.uptime)
        // The session's support, so the screens before the first event judge the pump as the session does.
        pump = PumpState(support: session.support)
        display = PumpState(support: session.support)
    }

    /// No directory means no durable place to record a bolus, and the ledger blocks every one.
    private nonisolated static func makeLedger(directory: URL?, clock: SessionClock) -> DurableBolusLedger {
        guard let directory else { return DurableBolusLedger(store: nil, now: clock.now(), clock: clock) }
        return DurableBolusLedger(
            store: RemoteBolusLedgerStore(url: directory.appendingPathComponent("bolus-ledger.json")),
            now: clock.now(), clock: clock)
    }

    /// The launch sequence: the session, notifications, the backup source and the watch, before any view
    /// appears. Call once from the app delegate's launch, with whether the app is in the foreground.
    public func launch(appActive: Bool) async {
        guard !started else { return }
        started = true
        launchStartedAt = now
        events.add(
            .app,
            "started, \(Self.appVersion) \(environment.appRevision), "
                + "iOS \(ProcessInfo.processInfo.operatingSystemVersionString)" + (isMock ? ", practice pump" : ""))
        deletePumpExports()
        if sceneActive == nil { sceneActive = appActive }
        if wipedOnLaunch {
            historyStore?.clear()
            await deletePumpLog()
            environment.glucoseSources.settings.removeAll()
            try? environment.glucoseSources.account.clear()
            await nightscout.disconnect()
            await alerts.resetForFreshInstall()
        }
        historyStore?.deleteGlucose(olderThan: now.addingTimeInterval(-historyRetention))
        // Every consumer subscribes before the session starts, so none misses an event.
        let alertEvents = await session.events()
        let appEvents = await session.events()
        // One stream each, so a remote whose host is busy doesn't hold up another's.
        var remoteEvents: [RemotePeer: AsyncStream<PumpEvent>] = [:]
        for (peer, _) in remoteTransports { remoteEvents[peer] = await session.events() }
        await alerts.start(events: alertEvents, pumpPaired: await session.pairing != nil)
        await startBackupSource()
        if backupSource == nil { await alerts.backupGlucoseChanged(nil) }
        applyFreshness()
        await shareAccessWithSession()
        await session.start(runTicker: environment.runsTimers)
        await session.setAppActive(sceneActive ?? appActive)
        pairing = await session.pairing
        // The session keeps no readings across launches, so until it reads the pump the widgets and the
        // Siri and Shortcuts actions keep what the last process published, aged on its own times, rather
        // than losing it. A launch iOS makes to answer Siri would otherwise answer "no reading".
        if pairing != nil { carriedSnapshot = environment.statusStore.load() }
        // A pump paired already (by an earlier launch) means onboarding is behind the user.
        if pairing != nil { settings.hasCompletedOnboarding = true }
        settings.settleFirstPairing(paired: pairing?.model)
        pump = await session.state
        await alertCeilingChanged()
        logbook = await session.historyEvents
        historySync = await session.historySync
        if case .idle(let synced?) = historySync { lastHistorySyncedAt = synced }
        await refreshBolusBlock()
        reloadHistory()
        recompute()
        launched = true
        startRemotes(appActive: sceneActive ?? appActive)
        let snapshots = await alerts.snapshots()
        tasks.append(Task { [weak self] in for await e in appEvents { await self?.handle(e) } })
        tasks.append(Task { [weak self] in for await s in snapshots { await self?.handle(s) } })
        for remote in remotes {
            guard let events = remoteEvents[remote.peer] else { continue }
            let host = remote.host
            tasks.append(Task { for await e in events { await host.pumpEvent(e) } })
        }
        if environment.runsTimers {
            // Ages what the screens, widgets and Live Activity show even when nothing new arrives.
            tasks.append(
                Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(60))
                        await self?.updatePrimaryHealth()
                        // A bolus record that couldn't be read is read again; once it reads, its outcomes block.
                        await self?.refreshBolusBlock()
                        // A backup source held after unclean starts starts again once its hold ends, the app
                        // in the background too.
                        await self?.resumeBackupSourceAfterHold()
                        // Loop runs its detector each loop cycle; here, each minute and after each sync.
                        await self?.checkMissedMeal()
                        // The pump's reading may have aged past its window: the backup's takes over now.
                        self?.recompute()
                        // Quiet mode's end may have come.
                        self?.applyQuiet()
                        self?.publishSurfaces()
                        self?.bedtimeEvent(.tick)
                        self?.nightscout.sync()
                        self?.noteStalledHistory()
                        self?.startBackUpIfChanged()
                        if let self, diagnosticsHistory.isDue(now: now) { await saveDiagnostics() }
                    }
                })
        }
        trackSettings()
        followNightFocus()
        for reader in statusReaders { reader.start() }
        // Left by an app that ended as a fill was started or given up.
        if nightscout.fillRequest == nil { await deleteReadBack() }
        startNightscout()
        publishSurfaces(appActive: sceneActive ?? appActive)
    }

    /// Every scene change, including `true` at launch in the foreground.
    public func sceneChanged(active: Bool) async {
        let changed = sceneActive != active
        sceneActive = active
        if active, launched { applyQuiet() }
        await session.setAppActive(active)
        for remote in remotes { remote.link.submit(.appActive(active)) }
        if active {
            await alerts.tick()
            await updatePrimaryHealth()
            await refreshBolusBlock()
        }
        publishSurfaces(appActive: active)
        // Closing the app from the app switcher leaves it first, so what led up to that is kept.
        if launched {
            if changed { events.add(.app, active ? "opened" : "left") }
            events.flush()
            await saveDiagnostics()
        }
        if active { startBackUpIfChanged() }
    }

    /// An orderly stop (tests, and the debug mock's switch).
    public func shutdown() async {
        for t in tasks { t.cancel() }
        tasks = []
        controlIQFocusOverdueCheck?.cancel()
        pumpSoundsOverdueCheck?.cancel()
        backupTask?.cancel()
        if let backupSource {
            await backupSource.stop()
            environment.glucoseSources.markCleanShutdown()
        }
        for reader in statusReaders { reader.stop() }
        nightscout.stop()
        await saveDiagnostics()
        await alerts.stop()
        await session.stop()
    }

    /// How long after a launch a Siri or Shortcuts action may wait for the pump's first reads.
    public static let firstReadWindow: TimeInterval = 30

    /// The app is starting, or started under `firstReadWindow` ago with a pump paired, so the connection's
    /// first reads may still be arriving, one event at a time, and the widgets' snapshot may still be the last
    /// process's. A Siri or Shortcuts action may then wait a few seconds for the value it gives to be current
    /// rather than answer from it. Nothing asks the pump for anything more. Only in a launch's first moments:
    /// a pump out of reach for longer isn't waited for on each ask.
    public var isAwaitingFirstPumpRead: Bool {
        guard let launchStartedAt else { return true }
        return (!launched || pairing != nil) && now.timeIntervalSince(launchStartedAt) < Self.firstReadWindow
    }

    /// The app's clock: the wall clock, or the scripted pump's in the mock and tests. Views read time here.
    public var now: Date { environment.clock() }

    // MARK: Events

    func handle(_ event: PumpEvent) async {
        switch event {
        case .readingsChanged(let changed, let state):
            carriedSnapshot = nil
            let previousIOB = pump.insulinOnBoard
            pump = state
            // A temp rate write a read has settled holds nothing more. Dropped then, not kept: settling compares
            // stamps a phone clock change moves, and a kept one could read as unsettled again after one.
            if tempBasalWrite?.answered == true, tempBasalWriteSettled { tempBasalWrite = nil }
            if controlIQWrite?.answered == true, controlIQWriteSettled { controlIQWrite = nil }
            if changed.contains(.alerts) {
                forgetGoneMalfunctionAcknowledgements()
                forgetGoneAlertClearOutcomes()
            }
            if changed.contains(.cgmHardwareInfo) { await applyTransmitterID() }
            if changed.contains(.insulinOnBoard), let iob = state.insulinOnBoard, iob != previousIOB {
                iobHistory.append(IOBSample(date: iob.measuredAt, iob: iob.value))
                iobHistory.removeAll { $0.date < now.addingTimeInterval(-Self.chartSpan) }
            }
            if changed.contains(.glucose), let g = state.glucose, g.source == .pump,
                liveGlucose.last.map({ $0.date < g.measuredAt }) ?? true
            {
                liveGlucose.append(GlucoseReading(date: g.measuredAt, mgdl: g.value.mgdl))
                liveGlucose.removeAll { $0.date < now.addingTimeInterval(-Self.chartSpan) }
                mergeChart()
            }
            // Both change together only when the home screen's mirror was read, which is where the arrow comes from.
            if changed.isSuperset(of: [.glucose, .cgmDisplay]), let g = state.glucose, g.source == .pump,
                let trend = g.value.trend
            {
                nightscout.note(trend, for: g.measuredAt)
            }
            if changed.contains(.lastBolus) { reloadHistory() }
            bedtimeReadingsChanged(changed, state)
            // A bolus starting addresses a missed-meal notice at once; a new profile may let the check run.
            if !changed.isDisjoint(with: [.bolusState, .lastBolus, .profile]) { await checkMissedMeal() }
        case .linkChanged(let link):
            if link != pump.link { noteLink(event) }
            pump.link = link
            pumpConnectedAt = link.isConnected ? pumpConnectedAt ?? now : nil
            if link == .connected {
                linkFailure = nil
                pairing = await session.pairing
            }
        case .disconnected(let reason):
            noteLink(event)
            lastDisconnect = reason
            pumpLinkLosses += 1
        case .connectionUnstable:
            noteLink(event)
            connectionUnstable = true
        case .connectionRestored:
            noteLink(event)
            connectionUnstable = false
        case .identified:
            // Another pump's readings are never carried onto this one.
            carriedSnapshot = nil
            pairing = await session.pairing
            if pairing != nil { settings.hasCompletedOnboarding = true }
            // A new pairing starts with an empty logbook.
            logbook = await session.historyEvents
            // The pump's model decides what the watch may do: the session set it without a reading change.
            pump = await session.state
            await alertCeilingChanged()
            recompute()
            await settingsChanged()
        case .alertsChanged:
            // Already in `state` from the `.readingsChanged` before it.
            break
        case .alertDismissed(let alert, let outcome):
            lastDismiss = (alert, outcome)
        case .pumpClockSet:
            // The change's logbook entry; the alerts post its notice.
            logbook = await session.historyEvents
        case .cartridgeProgress(let progress):
            cartridgeProgress.append(progress)
        case .bolusOutcome(let key, let outcome):
            let entry = await ledger.ledger.entry(key)
            latestOutcome = BolusStatus(key: key, outcome: outcome, requestedUnits: entry?.request.totalUnits, at: now)
            await refreshBolusBlock()
            liveActivityFlowStorage?.outcomeChanged(key, outcome)
        case .bolusOutcomesSaved, .bolusLaterPart:
            await refreshBolusBlock()
        case .pumpFound(let id, let name, let model, let rssi, let step):
            // 127 is CoreBluetooth's "unknown": listed, after every pump with a reading.
            pumpSignal[id] = rssi == 127 ? Int.min : rssi
            if let index = pumpsFound.firstIndex(where: { $0.peripheralID == id }) {
                // An advertisement with no step says nothing about it; one with a step moves it.
                if let step, pumpsFound[index].pairingStep != step { pumpsFound[index].pairingStep = step }
            } else {
                pumpsFound.append(FoundPump(peripheralID: id, name: name, model: model, pairingStep: step))
            }
            // Equal signals keep the order they were found in.
            let signal = pumpSignal
            let ordered = pumpsFound.enumerated().sorted {
                let a = signal[$0.element.peripheralID, default: .min]
                let b = signal[$1.element.peripheralID, default: .min]
                return a != b ? a > b : $0.offset < $1.offset
            }.map(\.element)
            if ordered != pumpsFound { pumpsFound = ordered }
        case .linkFailed(let failure):
            noteLink(event)
            linkFailure = failure
        case .historySync(let state):
            noteHistorySync(state, after: historySync)
            historySync = state
            if case .idle(let synced?) = state { lastHistorySyncedAt = synced }
            // Pages saved before a sync ended in an error or a pause count too, not only a finished sync.
            if state != .syncing {
                logbook = await session.historyEvents
                reloadHistory()
                await checkMissedMeal()
                nightscout.sync()
                // Up to a hundred reads: the pump's events go on being handled meanwhile.
                Task { await readSettingsForUpload() }
            }
        }
        await updatePrimaryHealth()
        recompute()
        publishSurfaces()
        controlIQFocusChanged()
        pumpSoundsFocusChanged()
    }

    /// Tells the backup source whether the pump's glucose is current, so a polling source speeds up as
    /// soon as it isn't. Checked on every pump event and every minute, because a reading goes stale with
    /// no event at all when the pump stops sending one.
    func updatePrimaryHealth() async {
        guard let backupSource else { return }
        await backupSource.setPrimaryHealthy(!pump.isGlucoseStale(thresholds: freshness, now: now))
    }

    func handle(_ snapshot: AlertSnapshot) async {
        alertSnapshot = snapshot
        await tellRemotes(snapshot)
        publishSurfaces()
    }

    // MARK: Derived state

    /// The glucose the screens show, merged with the backup source, and everything that follows from it.
    func recompute() {
        let (merged, _, provenance) = GlucoseArbiter.merge(
            pumpState: pump, pumpHistory: [], source: backup, thresholds: freshness, now: now)
        display = merged
        glucoseProvenance = provenance
    }

    /// Glucose, boluses and basal changes from the history store for the chart's day, merged with what arrived live.
    func reloadHistory() {
        guard let historyStore else { return }
        let range =
            now.addingTimeInterval(-Self.chartSpan)...now.addingTimeInterval(GlucoseFreshness.futureSkewTolerance)
        storedGlucose = historyStore.glucose(in: range)
        bolusMarkers = historyStore.boluses(in: range)
        deliveryChanges = historyStore.deliveryChanges(in: range)
        mergeChart()
    }

    @ObservationIgnored var storedGlucose: [GlucoseReading] = []

    func mergeChart() {
        let pumpSide = GlucoseArbiter.mergeHistory(pump: storedGlucose, source: liveGlucose)
        glucoseHistory = GlucoseArbiter.mergeHistory(pump: pumpSide, source: backup?.history ?? [])
    }

    /// The access the phone's own actions are judged by.
    public var access: AccessPolicy.AccessContext { settings.access(capabilities: display.capabilities) }

    /// Whether the phone's bolus button may be used now (the same checks the composer makes first).
    public var phoneBolusAvailability: DoseRefusal? {
        DoseComposer.availability(
            surface: .phoneUI, pump: display, access: access, bolusBlock: bolusBlock, insulinStopped: insulinIsStopped)
    }

    /// The last Control-IQ auto-correction the logbook knows of.
    public var lastAutoCorrection: Date? { logbook.first { $0.category == .autoCorrection }?.date }

    // MARK: Settings

    /// Applies every settings change to the parts that depend on it: the session's and the alerts'
    /// windows, the watch's config, the widgets and the Live Activity. Re-armed after each change.
    func trackSettings() {
        withObservationTracking {
            _ = settings.freshness
            _ = settings.watchPreferences
            _ = settings.macPreferences
            _ = settings.appleWatchPreferences
            _ = settings.access(capabilities: .unknown)
            _ = settings.remoteBolusLimitUnits
            _ = settings.liveActivityEnabled
            _ = settings.liveActivityBolusEnabled
            _ = settings.liveActivityLayout
            _ = settings.glucoseUnit
            _ = settings.showGlucoseUnitLabels
            _ = settings.bedtimeCheck
            _ = settings.quietNow
            _ = settings.quietUntil
            _ = settings.quietFollowsFocus
            _ = settings.controlIQFollowsFocus
            _ = settings.pumpSoundsFollowFocus
            _ = settings.missedMealPrefill
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // Re-armed first, so a change made while this one is applied is seen too.
                self.trackSettings()
                self.applyFreshness()
                self.applyQuiet()
                self.bedtimeEvent(.tick)
                await self.settingsChanged()
            }
        }
    }

    func applyFreshness() {
        let next = settings.freshness
        guard next != lastAppliedFreshness else { return }
        lastAppliedFreshness = next
        freshness = next
        freshnessTask = Task { [previous = freshnessTask, session, alerts] in
            await previous?.value
            await session.setFreshness(next)
            await alerts.freshnessChanged(next)
        }
        recompute()
    }

    func settingsChanged() async {
        await shareAccessWithSession()
        // The phone's read-only switch holds a Focus's Exercise or Sleep back, and lets it go; turning off
        // following a Focus forgets what waits. Turning it off for the pump's sounds puts back what one changed.
        controlIQFocusChanged()
        pumpSoundsFocusChanged()
        for remote in remotes { await remote.host.settingsChanged(remoteSettings(for: remote.peer)) }
        // The remotes' missed-meal pre-fill follows the setting.
        if let snapshot = alertSnapshot {
            await tellRemotes(snapshot)
        }
        publishSurfaces()
    }

    func tellRemotes(_ snapshot: AlertSnapshot) async {
        for remote in remotes {
            await remote.host.alertsChanged(
                snapshot.active, missedMealPrefill: missedMealPrefill(for: snapshot.missedMeal),
                raisedAt: snapshot.raisedAt)
        }
    }

    /// Settings a remote's host reads, now.
    func remoteSettings(for peer: RemotePeer) -> RemoteSettings {
        settings.remoteSettings(for: peer, capabilities: display.capabilities, freshness: freshness)
    }
}
