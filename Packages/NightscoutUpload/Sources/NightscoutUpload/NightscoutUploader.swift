import Foundation
import faBolusCore

/// What the phone holds now, to be compared with what the site has.
public struct UploadJob: Sendable {
    /// The pump's records from `start` on, and how much of its log they cover. `nil` when nothing in the history
    /// changed since a job that sent everything.
    public struct History: Sendable {
        public let records: PumpRecords
        public let coverage: UploadBuilder.Coverage?
        public let start: Date
        public let arrows: ReadingArrows
        public let backup: BackupGlucose?

        public init(
            records: PumpRecords, coverage: UploadBuilder.Coverage?, start: Date,
            arrows: ReadingArrows = ReadingArrows(), backup: BackupGlucose? = nil
        ) {
            self.records = records
            self.coverage = coverage
            self.start = start
            self.arrows = arrows
            self.backup = backup
        }
    }

    public let builder: UploadBuilder
    public let history: History?
    public let status: NightscoutStatus?
    public let profile: NightscoutProfile?
    /// The serial of the pump the profile's settings are.
    public let pump: UInt32?
    /// When the sensor in use started.
    public let sensorStarted: Date?

    public init(
        builder: UploadBuilder, history: History?, status: NightscoutStatus?, profile: NightscoutProfile?,
        pump: UInt32? = nil, sensorStarted: Date? = nil
    ) {
        self.pump = pump
        self.sensorStarted = sensorStarted
        self.builder = builder
        self.history = history
        self.status = status
        self.profile = profile
    }
}

public struct UploadReport: Hashable, Sendable {
    /// One request, for the event log.
    public struct Request: Hashable, Sendable {
        public let collection: NightscoutCollection
        public let records: Int
        /// The time of the newest record in it.
        public let newest: Date?
        public let seconds: Double
        /// `nil` when the site took it.
        public let failure: NightscoutFailure?

        public init(
            collection: NightscoutCollection, records: Int, newest: Date?, seconds: Double,
            failure: NightscoutFailure? = nil
        ) {
            self.collection = collection
            self.records = records
            self.newest = newest
            self.seconds = seconds
            self.failure = failure
        }
    }

    /// Records the site still has to be sent.
    public var waiting = 0
    /// When the site last accepted anything, in this job or before it.
    public var acceptedAt: Date?
    /// Why the job stopped, when it did.
    public var failure: NightscoutFailure?
    /// What the job made of the history: how many treatments and readings the site lacked, and the pump's newest reading
    /// on this phone, sent or not. `nil` when the history wasn't looked at.
    public var lacked: Lacked?
    /// The requests made, in their order, a failed one last.
    public var requests: [Request] = []

    public struct Lacked: Hashable, Sendable {
        public let treatments: Int
        public let readings: Int
        public let newestReading: Date?

        public init(treatments: Int, readings: Int, newestReading: Date?) {
            self.treatments = treatments
            self.readings = readings
            self.newestReading = newestReading
        }
    }

    public init(waiting: Int = 0, acceptedAt: Date? = nil, failure: NightscoutFailure? = nil) {
        self.waiting = waiting
        self.acceptedAt = acceptedAt
        self.failure = failure
    }
}

/// Sends a job's records, one request at a time, and notes each request the site accepted before the next goes out.
/// The caller runs one job at a time: a second would start from what the first hasn't noted yet.
public actor NightscoutUploader {
    private let api: any NightscoutAPI
    private let site: NightscoutSite
    private let file: SentLedgerFile
    private let clock: @Sendable () -> Date
    private var ledger: SentLedger

    public init(
        api: any NightscoutAPI, site: NightscoutSite, file: SentLedgerFile, clock: @escaping @Sendable () -> Date
    ) {
        self.api = api
        self.site = site
        self.file = file
        self.clock = clock
        ledger = file.load(site: site.address)
    }

    /// How long past the window's start the ledger remembers a record.
    static let margin: TimeInterval = 86_400

    /// It ends at the first failure: whatever stopped one request would stop the next.
    public func run(_ job: UploadJob) async -> UploadReport {
        var report = UploadReport()
        do throws(NightscoutFailure) {
            try await send(job, &report)
        } catch {
            report.failure = error
        }
        report.acceptedAt = ledger.acceptedAt
        return report
    }

    private func send(
        _ job: UploadJob, _ report: inout UploadReport
    ) async throws(NightscoutFailure) {
        if let history = job.history {
            let held = ledger
            let items = held.oneReadingEach(
                job.builder.items(
                    history.records, coverage: history.coverage, from: history.start, arrows: history.arrows,
                    backup: history.backup, sentAt: held.date(of:), sentWhole: held.isWhole),
                pumpReadingAt: history.backup?.pumpReadingAt)
            // Newest first: after a day offline, what people following the site need most is now.
            let pending = try encoded { try ledger.pending(items) }.reversed()
            report.waiting = pending.count
            let readings = pending.count { $0.kind.isReading }
            report.lacked = .init(
                treatments: pending.count - readings, readings: readings,
                newestReading: history.records.glucose.map(\.date).max())
            for batch in UploadBatch.batches(Array(pending)) {
                try await add(
                    try encoded { try batch.json() }, to: NightscoutCollection(batch.collection),
                    records: batch.items.count, newest: batch.items.map(\.date).max(), &report)
                try encoded { try ledger.accepted(batch) }
                try note()
                report.waiting -= batch.items.count
            }
            ledger.prune(before: history.start.addingTimeInterval(-Self.margin), keeping: items)
        }
        if let started = job.sensorStarted {
            let isNew = ledger.isNewSensor(startedAt: started)
            if isNew {
                let sensor = job.builder.sensorChange(startedAt: started)
                try await add(
                    try encoded { try UploadItem.encoder.encode([sensor.body]) }, to: .treatments, newest: started,
                    &report)
                ledger.sensorStarted = started
            }
            // Kept with the next thing the site accepts, the status every few minutes, when nothing was sent now.
            ledger.sensorSeenAt = clock()
            if isNew { try note() }
        }
        if let profile = job.profile.flatMap({ ledger.completed($0, pump: job.pump) }),
            profile.fingerprint != ledger.profile
        {
            try await add(try encoded { try UploadItem.encoder.encode([profile]) }, to: .profile, &report)
            ledger.profile = profile.fingerprint
            if let settings = profile.settings, let pump = job.pump {
                ledger.settings = settings
                ledger.others = profile.others
                ledger.settingsPump = pump
            }
            try note()
        }
        if let status = job.status, ledger.isDue(statusFrom: status.at, now: clock()) {
            try await add(
                try encoded { try UploadItem.encoder.encode([status]) }, to: .devicestatus, newest: status.at, &report)
            ledger.statusAt = status.at
            try note()
        }
    }

    // MARK: A fill

    /// What a fill from `start` would send now, by all that the site holds of those days. It is asked for every time: what
    /// was free a while ago may not be.
    /// - Parameter window: how far back the regular upload goes by itself.
    public func planFill(
        _ source: FillSource, from start: Date, window: TimeInterval, builder: UploadBuilder
    ) async throws(NightscoutFailure) -> FillPlan {
        let site = try await SiteRecords.read(
            api, from: start.addingTimeInterval(-FillPlan.before - FillPlan.longestRate),
            to: clock().addingTimeInterval(86_400))
        let regular = max(builder.choices.since[.basal] ?? .distantFuture, clock().addingTimeInterval(-window))
        return FillPlan.make(
            source, from: start, site: site, sent: ledger.names, regular: regular,
            builder: UploadBuilder(identity: builder.identity, choices: builder.choices.filling(from: start)))
    }

    /// Sends `items` of a plan just made, newest first, telling `progress` after each request how many the site took.
    public func sendFill(
        _ items: [UploadItem], progress: @Sendable (Int) async -> Void
    ) async throws(NightscoutFailure) {
        for batch in UploadBatch.batches(items.reversed()) {
            try await add(try encoded { try batch.json() }, to: NightscoutCollection(batch.collection))
            // In the ledger too: a rate that began before its switch was turned on keeps the start it now has.
            try encoded { try ledger.accepted(batch) }
            await progress(batch.items.count)
            try note()
        }
    }

    /// Adds `body` and notes in `report` how that went.
    private func add(
        _ body: Data, to collection: NightscoutCollection, records: Int = 1, newest: Date? = nil,
        _ report: inout UploadReport
    ) async throws(NightscoutFailure) {
        let began = ContinuousClock.now
        func request(_ failure: NightscoutFailure?) -> UploadReport.Request {
            let took = (ContinuousClock.now - began).components
            return .init(
                collection: collection, records: records, newest: newest,
                seconds: Double(took.seconds) + Double(took.attoseconds) / 1e18, failure: failure)
        }
        do throws(NightscoutFailure) { try await add(body, to: collection) } catch {
            report.requests.append(request(error))
            throw error
        }
        report.requests.append(request(nil))
    }

    private func add(_ body: Data, to collection: NightscoutCollection) async throws(NightscoutFailure) {
        // A switch turned off or a site disconnected stops the rest at once.
        guard !Task.isCancelled else { throw .cancelled }
        try await api.add(body, to: collection)
    }

    /// Notes what was accepted, even when the job was cancelled meanwhile: the site has it.
    private func note() throws(NightscoutFailure) {
        ledger.acceptedAt = clock()
        do { try file.save(ledger) } catch { throw .notSaved }
    }

    /// Encoding fails only for a number that isn't one, which the builder leaves out.
    private func encoded<Value>(_ work: () throws -> Value) throws(NightscoutFailure) -> Value {
        do { return try work() } catch { throw .notSaved }
    }
}

extension NightscoutCollection {
    init(_ collection: UploadBatch.Collection) {
        switch collection {
        case .treatments: self = .treatments
        case .entries: self = .entries
        }
    }
}
