import Foundation
import NightscoutUpload
import Observation
import PumpSession
import TandemBLE
import faBolusCore

/// The Nightscout upload as its settings page sees it: the site, what may be sent, and how sending goes. After each
/// history sync it compares what the phone holds of the pump's records with what the site has accepted, and sends the
/// rest in a task of its own. Nothing waits on it, and nothing from the site reaches the rest of the app.
@Observable @MainActor
public final class NightscoutModel {
    public enum Checking: Sendable, Hashable {
        case idle, running
        case failed(String)
    }

    /// What the app hands over when there may be something to send.
    struct Source {
        var current: @MainActor () async -> Current
        /// `nil` when this phone has nowhere to keep history.
        var records: @Sendable (ClosedRange<Date>) async throws -> PumpRecords?
        /// The backup CGM's readings, as this phone kept them.
        var backup: @Sendable (ClosedRange<Date>) async throws -> [GlucoseReading] = { _ in [] }
        /// `nil` when this phone has nowhere to keep what the pump sends for a fill.
        var pumpLog: PumpLogReader?
    }

    struct Current: Sendable {
        /// The pump's own state: its glucose is never the backup CGM's.
        var pump: PumpState
        var freshness: FreshnessThresholds
        var coverage: UploadBuilder.Coverage?
        /// The sensor's details as the app shows them. The transmitter's ID goes only with its switch.
        var sensor = NightscoutSensor.Details()
        var phone: PhoneBattery?

        /// When the sensor in use started. `nil` unless the pump says one runs, or for a time no sensor lasts.
        func sensorStarted(now: Date) -> Date? {
            guard pump.cgmSessionRunning?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now) == true,
                let started = sensor.started, started <= now, now.timeIntervalSince(started) < 30 * 86_400
            else { return nil }
            return started
        }
    }

    /// How long the phone keeps history while it uploads, and so how long a gap it can make up for.
    public static let window: TimeInterval = 7 * 86_400

    public var connection: NightscoutConnection? { saved?.connection }
    public var choices: UploadChoices { saved?.choices ?? UploadChoices() }
    public private(set) var checking = Checking.idle
    /// How the last upload went.
    public private(set) var report = UploadReport()
    public private(set) var profileProblem: NightscoutProfile.Problem?
    /// This phone's history can't be opened, so nothing of it is sent.
    private(set) var lacksHistory = false
    var saved: NightscoutStore.Saved?
    /// The fill under way, or how the last one ended since the app started.
    public internal(set) var fill: Fill?
    /// Why it waits, when something went wrong.
    var fillProblem: String?

    @ObservationIgnored let store: NightscoutStore
    @ObservationIgnored var fillRequest: FillRequest?
    /// The switches the plan shown was made with.
    @ObservationIgnored var fillChoices: UploadChoices?
    @ObservationIgnored var fillFailures = 0
    @ObservationIgnored var fillNotBefore = -Double.infinity
    @ObservationIgnored private let ledger: SentLedgerFile?
    @ObservationIgnored private let makeAPI: @Sendable (NightscoutSite, NightscoutToken) -> any NightscoutAPI
    @ObservationIgnored private let backgroundTime: (any LinkBackgroundTime)?
    @ObservationIgnored private let timeZone: @Sendable () -> TimeZone
    @ObservationIgnored let clock: @Sendable () -> Date
    @ObservationIgnored let uptime: @Sendable () -> Double
    /// A line for the event log, with nothing private in it.
    @ObservationIgnored let log: @MainActor (String) -> Void
    /// The debug mock's made-up records must never reach a real site.
    @ObservationIgnored let disabled: Bool

    @ObservationIgnored var source: Source?
    @ObservationIgnored private var uploader: NightscoutUploader?
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    /// Something changed while an upload ran, so another follows it.
    @ObservationIgnored private var again = false
    /// How many changes to the connection are under way.
    @ObservationIgnored private var holds = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var notBefore = -Double.infinity
    /// The site has all of the phone's history that it should.
    @ObservationIgnored private(set) var isUpToDate = false
    /// What the last upload that sent everything was made from. Nothing in the history is read again until it changes.
    @ObservationIgnored private var sentBasis: Basis?
    @ObservationIgnored private var arrows = ReadingArrows()
    @ObservationIgnored private var backupArrows = ReadingArrows()
    /// What the backup CGM gave since the app started, mg/dL by time. The source keeps only its newest LOW, and the
    /// history none, so each is kept here.
    @ObservationIgnored private var backupReadings: [Date: Int] = [:]

    private struct Basis: Equatable {
        var pump: UInt32?
        var ranges: [ClosedRange<UInt32>]
        /// The end a basal rate or a mode still running is sent with.
        var runningEnd: Date?
        var choices: UploadChoices
        var arrows: ReadingArrows
        var backup: [Date: Int]
    }

    init(
        store: NightscoutStore, ledger: SentLedgerFile?,
        makeAPI: @escaping @Sendable (NightscoutSite, NightscoutToken) -> any NightscoutAPI,
        backgroundTime: (any LinkBackgroundTime)? = nil, disabled: Bool = false,
        timeZone: @escaping @Sendable () -> TimeZone = { .current },
        clock: @escaping @Sendable () -> Date, uptime: @escaping @Sendable () -> Double,
        log: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.log = log
        self.store = store
        self.ledger = ledger
        self.makeAPI = makeAPI
        self.backgroundTime = backgroundTime
        self.disabled = disabled
        self.timeZone = timeZone
        self.clock = clock
        self.uptime = uptime
        saved = store.load()
        fillRequest = saved == nil ? nil : store.fill
        if fillRequest != nil { fill = .checking }
    }

    /// Called once, at the end of the launch.
    func start(_ source: Source) {
        guard !disabled else { return }
        self.source = source
        sync()
    }

    func stop() {
        source = nil
        again = false
        task?.cancel()
    }

    // MARK: Connecting

    /// Something is being sent, or would be.
    public var isUploading: Bool { UploadChoices.Choice.allCases.contains(where: choices.isOn) }

    /// Checks the site and the token, and saves them once every check has passed. Nothing is sent until a switch is on.
    public func connect(address: String, token: String) async {
        guard checking != .running else { return }
        guard !disabled else {
            checking = .failed("Nightscout is off while the mock pump runs.")
            return
        }
        guard ledger != nil else {
            checking = .failed("This iPhone has nowhere to note what was sent.")
            return
        }
        let site: NightscoutSite
        do throws(NightscoutSite.AddressProblem) { site = try NightscoutSite(address) } catch {
            checking = .failed(error.message)
            return
        }
        guard let token = NightscoutToken(token) else {
            checking = .failed(NightscoutToken.shapeMessage)
            return
        }
        checking = .running
        let check: SiteCheck
        do throws(NightscoutFailure) { check = try await SiteCheck.run(makeAPI(site, token)) } catch {
            log("site not connected: \(error.code)")
            if checking == .running { checking = .failed(error.message) }
            return
        }
        // Disconnected while the site was being checked.
        guard checking == .running else { return }
        if connection?.site != site { await cancelFill() }
        await holding {
            // Or while the upload under way was stopped.
            guard checking == .running else { return }
            do {
                if connection?.site != site { try ledger?.remove() }
                saved = try store.connect(
                    NightscoutConnection(site: site, check: check, connectedAt: clock()), token: token)
                checking = .idle
                log("site connected")
            } catch {
                checking = .failed("The access token couldn’t be saved to the Keychain.")
            }
            startOver()
        }
        sync()
    }

    /// Asks the site again what it says of itself, as its page opens: its settings may have changed since it was
    /// connected. No answer changes nothing.
    public func lookAgain() async {
        guard !disabled, checking != .running, let saved, !saved.connection.refused else { return }
        guard let status = try? await makeAPI(saved.connection.site, saved.token).status(),
            // Still the site it was asked of.
            var now = connection, now.site == saved.connection.site
        else { return }
        now.version = status.version
        now.snoozesAlarms = status.snoozesAlarms
        now.showsSensor = status.showsSensor
        guard now != connection else { return }
        self.saved?.connection = now
        store.save(now)
    }

    /// Forgets the site and its token. What was sent stays there.
    public func disconnect() async {
        if connection != nil { log("site disconnected") }
        await cancelFill()
        await holding {
            saved = nil
            // One that can't be removed is ignored later: it has no connection, or names another site.
            try? store.disconnect()
            try? ledger?.remove()
            checking = .idle
            startOver()
        }
    }

    /// Stops an upload under way and waits for it to end, so it can't write what it accepted under the next site.
    func holding(_ change: () -> Void) async {
        holds += 1
        task?.cancel()
        await task?.value
        change()
        holds -= 1
    }

    private func startOver() {
        uploader = nil
        report = UploadReport()
        profileProblem = nil
        sentBasis = nil
        forgetFailures()
    }

    // MARK: Choices

    public func isOn(_ choice: UploadChoices.Choice) -> Bool { choices.isOn(choice) }

    /// Turned on, it sends from now on. Turned off, a request already on its way is stopped if it still can be.
    public func set(_ choice: UploadChoices.Choice, on: Bool) {
        guard on != isOn(choice) else { return }
        log("\(choice.rawValue) turned \(on ? "on" : "off")")
        change { on ? $0.turnOn(choice, from: clock()) : $0.turnOff(choice) }
        if !on, let task {
            again = true
            task.cancel()
        }
        if choice == .profile { profileProblem = nil }
        // Those kept from before may never have been sent.
        if choice == .settings { store.save(nil as SettingsRead?) }
        sync()
    }

    private func change(_ change: (inout UploadChoices) -> Void) {
        guard var choices = saved?.choices else { return }
        change(&choices)
        saved?.choices = choices
        store.save(choices)
    }

    /// The pump gave this arrow with its reading from `date`. It goes with the next upload.
    func note(_ trend: GlucoseTrend, for date: Date) {
        guard !disabled, isOn(.glucose) else { return }
        arrows.note(trend, for: date, now: clock())
    }

    /// The backup CGM gave a reading or a LOW. Sent at once while the pump is away: the app may be awake for this
    /// reading alone.
    func backupChanged(_ state: GlucoseSourceState) {
        guard !disabled, isOn(.backupGlucose) else { return }
        let now = clock()
        if let latest = state.latest, let trend = latest.trend {
            backupArrows.note(trend, for: latest.date, now: now)
        }
        for reading in state.history { backupReadings[reading.date] = reading.mgdl }
        if let low = state.belowRangeAt { backupReadings[low] = GlucoseOutOfRange.low.historyMgdl }
        backupReadings = backupReadings.filter { now.timeIntervalSince($0.key) < Self.window }
        sync()
    }

    // MARK: Settings only the upload needs

    func needsSettings(pump: UInt32, activeProfile: Int) -> Bool {
        guard !disabled, isOn(.settings) else { return false }
        return store.settingsRead?.isEnough(pump: pump, activeProfile: activeProfile, now: clock()) != true
    }

    func settingsWereRead(pump: UInt32, activeProfile: Int) {
        store.save(SettingsRead(pump: pump, activeProfile: activeProfile, at: clock()))
        sync()
    }

    // MARK: Sending

    /// What is wrong, in words for the page; `nil` when nothing is.
    public var problem: String? {
        if connection?.refused == true { return NightscoutFailure.refused.message + " Save it again, or a new one." }
        if let failure = report.failure { return failure.message }
        guard lacksHistory, choices.earliest != nil else { return nil }
        return "faBolus can’t open its history on this iPhone, so no glucose, boluses or basal are sent."
    }

    /// Tries at once, without the wait after a failure.
    public func tryAgain() {
        forgetFailures()
        sync()
    }

    /// There may be something to send: a history sync ended, a minute passed or the choices changed. Returns at once.
    func sync() {
        guard holds == 0, source != nil, isUploading, connection?.refused == false, uptime() >= notBefore else {
            return
        }
        guard task == nil else {
            again = true
            return
        }
        task = Task { await run() }
    }

    private func run() async {
        var ranOut = false
        let time = backgroundTime?.begin { [weak self] in
            ranOut = true
            self?.task?.cancel()
        }
        repeat {
            again = false
            await upload()
            if !Task.isCancelled { await followFill() }
        } while again && !Task.isCancelled && uptime() >= notBefore
        time?.cancel()
        task = nil
        if again, !ranOut { sync() }
    }

    private func upload() async {
        isUpToDate = false
        guard let saved, let source, let ledger, connection?.refused == false else { return }
        let now = clock(), choices = saved.choices
        let current = await source.current()
        // The pump's own reading may still come, unless the pump is away.
        let waited = current.pump.link.isConnected ? now.addingTimeInterval(-BackupGlucose.wait) : now

        let basis = Basis(
            pump: current.coverage?.pump, ranges: current.coverage?.ranges ?? [],
            runningEnd: choices.isOn(.basal) || choices.isOn(.modes)
                ? current.coverage.map { UploadBuilder.runningEnd(syncedAt: $0.syncedAt) } : nil, choices: choices,
            arrows: arrows, backup: choices.isOn(.backupGlucose) ? backupReadings.filter { $0.key <= waited } : [:])
        let nothingNew = choices.earliest == nil || basis == sentBasis
        var history: UploadJob.History?
        if let earliest = choices.earliest, basis != sentBasis {
            let start = max(earliest, now.addingTimeInterval(-Self.window))
            do {
                // A pump whose clock runs a little ahead has records from a moment to come.
                let end = now.addingTimeInterval(GlucoseFreshness.futureSkewTolerance)
                let records = try await source.records(min(start, end)...end)
                if records == nil, !lacksHistory { log("FAILED: this iPhone's history isn't open; none of it is sent") }
                lacksHistory = records == nil
                if let records {
                    var backup: BackupGlucose?
                    if choices.isOn(.backupGlucose) {
                        let kept = start < waited ? try await source.backup(start...waited) : []
                        backup = BackupGlucose(
                            readings: kept + basis.backup.map { GlucoseReading(date: $0.key, mgdl: $0.value) },
                            arrows: backupArrows,
                            pumpReadingAt: current.pump.glucose?.measuredAt)
                    }
                    history = .init(
                        records: records, coverage: current.coverage, start: start, arrows: basis.arrows, backup: backup
                    )
                }
            } catch {
                let error = error as NSError
                log("FAILED: this iPhone's history not read: \(error.domain) \(error.code)")
            }
        }
        var profile: NightscoutProfile?, problem: NightscoutProfile.Problem?
        if choices.isOn(.profile), let value = current.pump.profile?.value {
            do throws(NightscoutProfile.Problem) {
                profile = try NightscoutProfile(
                    value, settings: choices.isOn(.settings) ? .init(current.pump) : nil,
                    others: choices.isOn(.settings) ? current.pump.personalProfiles?.value : nil,
                    timeZone: timeZone(), from: now)
            } catch { problem = error }
        }
        profileProblem = problem
        var sensor: NightscoutSensor?
        if choices.isOn(.sensor) {
            var details = current.sensor
            if !choices.isOn(.transmitterID) { details.transmitterID = nil }
            sensor = NightscoutSensor(current.pump, details: details, freshness: current.freshness, now: now)
        }
        let status = NightscoutStatus(
            choices.isOn(.statusAndChanges) ? current.pump : nil, sendsMode: choices.isOn(.modes), sensor: sensor,
            phone: choices.isOn(.phone) ? current.phone : nil, freshness: current.freshness, now: now)
        guard !Task.isCancelled, history != nil || profile != nil || status != nil else {
            isUpToDate = nothingNew
            return
        }

        let uploader = uploader(for: saved, ledger)
        var report = await uploader.run(
            UploadJob(
                builder: UploadBuilder(identity: saved.identity, choices: choices), history: history, status: status,
                profile: profile, pump: current.coverage?.pump,
                sensorStarted: choices.isOn(.statusAndChanges) ? current.sensorStarted(now: now) : nil))
        if history == nil { report.waiting = self.report.waiting }
        let done = report
        defer { if let line = done.logLine(retryIn: max(0, notBefore - uptime())) { log(line) } }
        switch report.failure {
        case nil:
            if history != nil { sentBasis = basis }
            isUpToDate = nothingNew || history != nil
            forgetFailures()
        case .cancelled:
            // The next sync sends the rest.
            report.failure = nil
        case .refused: noteRefusal()
        case .some:
            failures += 1
            notBefore = uptime() + Self.wait(afterFailures: failures)
        }
        self.report = report
    }

    /// The one for `saved`: it alone writes the ledger.
    private func uploader(for saved: NightscoutStore.Saved, _ ledger: SentLedgerFile) -> NightscoutUploader {
        let uploader =
            self.uploader
            ?? NightscoutUploader(
                api: makeAPI(saved.connection.site, saved.token), site: saved.connection.site, file: ledger,
                clock: clock)
        self.uploader = uploader
        return uploader
    }

    func currentUploader() -> (uploader: NightscoutUploader, builder: UploadBuilder)? {
        guard let saved, let ledger else { return nil }
        return (uploader(for: saved, ledger), UploadBuilder(identity: saved.identity, choices: saved.choices))
    }

    func noteRefusal() {
        saved?.connection.refused = true
        if let connection { store.save(connection) }
    }

    /// A minute, then twice as long each time, up to half an hour.
    static func wait(afterFailures count: Int) -> Double { min(60 * pow(2, Double(count - 1)), 30 * 60) }

    private func forgetFailures() {
        failures = 0
        notBefore = -.infinity
        fillFailures = 0
        fillNotBefore = -.infinity
    }
}

extension UploadReport {
    /// What a job did, for the event log; `nil` when it had nothing to do.
    func logLine(retryIn seconds: Double) -> String? {
        guard failure != nil || !requests.isEmpty else { return nil }
        func count(_ number: Int, _ collection: NightscoutCollection) -> String {
            switch collection {
            case .treatments: "\(number) treatment\(number == 1 ? "" : "s")"
            case .entries: "\(number) reading\(number == 1 ? "" : "s")"
            case .devicestatus: "status"
            case .profile: "profile"
            }
        }
        var parts = requests.map { request in
            let took = String(format: "%.1f s", request.seconds)
            let what = count(request.records, request.collection)
            if let failure = request.failure { return "FAILED \(what): \(failure.code) after \(took)" }
            let newest = request.collection == .entries ? request.newest : nil
            return "sent \(what)" + (newest.map { ", the newest from \(EventLog.time($0))," } ?? "") + " in \(took)"
        }
        // It stopped between two requests.
        if let failure, requests.last?.failure == nil { parts.append("FAILED: \(failure.code)") }
        if let lacked {
            func left(_ all: Int, _ collection: NightscoutCollection) -> Int {
                let sent = requests.filter { $0.collection == collection && $0.failure == nil }
                return max(0, all - sent.reduce(0) { $0 + $1.records })
            }
            let treatments = left(lacked.treatments, .treatments), readings = left(lacked.readings, .entries)
            if treatments + readings > 0 {
                parts.append("still to send \(count(treatments, .treatments)) and \(count(readings, .entries))")
            }
            parts.append(
                "pump's newest reading here " + (lacked.newestReading.map(EventLog.time) ?? "none"))
        }
        if failure != nil, seconds > 0 { parts.append("next try in \(Int(seconds.rounded())) s") }
        return parts.joined(separator: "; ")
    }
}

extension AppModel {
    /// How far back this phone keeps history: longer while it's uploaded, so a long time offline is made up for.
    var historyRetention: TimeInterval { nightscout.isUploading ? NightscoutModel.window : Self.shortestHistory }

    /// The sensor as the CGM details and Home show it.
    func sensorDetails(now: Date) -> NightscoutSensor.Details {
        let shown = pumpDisplay(now: now), isG6 = pump.cgmSession?.value.sensor == .g6
        let id = pump.cgmHardwareInfo?.value
        let runs = pump.cgmSessionRunning?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
        return .init(
            started: shown.cgmSessionTimes?.sensorStarted, lastCalibration: shown.cgmSessionTimes?.lastCalibration,
            // One that ended has none left, which would read as expired.
            timeLeft: runs == true ? shown.sensorTimeRemaining : nil, transmitterBattery: shown.transmitterBattery,
            transmitterID: isG6 && DexcomSensorEntry.transmitterIsSet(id) ? id : nil)
    }

    func startNightscout() {
        let store = historyStore
        nightscout.start(
            .init(
                current: { [weak self] in
                    guard let self else { return .init(pump: PumpState(), freshness: .standard) }
                    let held = await session.heldHistory
                    return .init(
                        pump: pump, freshness: freshness,
                        coverage: held.map { .init(pump: $0.pump, ranges: $0.ranges, syncedAt: $0.syncedAt) },
                        sensor: sensorDetails(now: environment.clock()),
                        // Reading it has iOS watch the battery, so only while it's sent.
                        phone: nightscout.isOn(.phone) ? environment.phoneBattery() : nil)
                },
                records: {
                    try await store?.pumpRecordsInBackground(in: $0, sourceID: HistoryStoreSink.sourceID)
                },
                backup: {
                    try await store?.glucoseInBackground(in: $0, notFrom: HistoryStoreSink.sourceID) ?? []
                }, pumpLog: pumpLogReader()))
    }
}
