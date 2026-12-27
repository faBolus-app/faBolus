import Foundation
import Synchronization
import Testing
import faBolusCore

@testable import NightscoutUpload

/// A site in memory that keeps records as Nightscout does, and fails when told to.
final class MemorySite: NightscoutAPI {
    struct State {
        var site = FakeSite()
        var requests: [NightscoutCollection] = []
        var statuses = 0
        var profiles = 0
        /// Answers with a failure after taking this many more requests.
        var failsAfter = Int.max
        /// Takes the records and loses the answer.
        var losesAnswer = false
        var failure = NightscoutFailure.offline
        /// What asking for its records fails with.
        var readFailure: NightscoutFailure?
    }
    let state = Mutex(State())

    func status() async throws(NightscoutFailure) -> SiteStatus { SiteStatus(version: "15.0.9") }
    func isOpenToAnyone() async -> Bool? { false }

    func treatments(from start: Date, to end: Date) async throws(NightscoutFailure) -> [SiteTreatment] {
        let (held, failure) = state.withLock { state in
            ((try? JSONSerialization.data(withJSONObject: Array(state.site.treatments.values))), state.readFailure)
        }
        if let failure { throw failure }
        let list = held.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        var found: [SiteTreatment] = []
        for item in list {
            if let treatment = try SiteTreatment(item), treatment.date >= start, treatment.date < end {
                found.append(treatment)
            }
        }
        return found
    }

    func readings(from start: Date, to end: Date) async throws(NightscoutFailure) -> [Date] {
        state.withLock { Array($0.site.entries.keys) }.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            .filter { $0 >= start && $0 < end }
    }

    func add(_ body: Data, to collection: NightscoutCollection) async throws(NightscoutFailure) {
        let failure = state.withLock { state -> NightscoutFailure? in
            state.requests.append(collection)
            let fails = state.failsAfter <= 0
            state.failsAfter -= 1
            if !fails || state.losesAnswer {
                switch collection {
                case .treatments: try? state.site.take(body, to: .treatments)
                case .entries: try? state.site.take(body, to: .entries)
                case .devicestatus: state.statuses += 1
                case .profile: state.profiles += 1
                }
            }
            return fails ? state.failure : nil
        }
        if let failure { throw failure }
    }
}

/// Jobs sent to a site through the ledger on disk, as the app runs them.
@Suite struct UploaderTests {
    let site = MemorySite()
    let file = SentLedgerFile(
        url: FileManager.default.temporaryDirectory.appendingPathComponent("ns-\(UUID().uuidString).json"))

    /// A new one, as after a relaunch.
    func uploader(at now: Date = minutes(120)) throws -> NightscoutUploader {
        NightscoutUploader(api: site, site: try NightscoutSite("https://example.com"), file: file, clock: { now })
    }

    func job(
        _ records: PumpRecords = PumpRecords(), status: NightscoutStatus? = nil, profile: NightscoutProfile? = nil
    ) -> UploadJob {
        UploadJob(
            builder: builder(), history: .init(records: records, coverage: nil, start: t0.addingTimeInterval(-3600)),
            status: status, profile: profile)
    }

    var records: PumpRecords {
        PumpRecords(
            glucose: (0..<250).map { .init(date: minutes(Double($0) / 5), mgdl: 100, record: record(UInt32($0))) },
            boluses: (0..<3).map {
                PumpBolus(
                    date: minutes(Double($0)), units: 1, bolusId: nil, detail: nil, record: record(1000 + UInt32($0)))
            })
    }

    func status(at date: Date) throws -> NightscoutStatus {
        var state = PumpState()
        state.reservoirUnits = Observed(120, measuredAt: date, receivedAt: date)
        return try #require(NightscoutStatus(state, freshness: .standard, now: date))
    }

    @Test func everythingIsSentOnceAndNothingAgainAfterARelaunch() async throws {
        defer { try? file.remove() }
        let report = try await uploader().run(job(records))
        #expect(report.waiting == 0 && report.acceptedAt == minutes(120) && report.failure == nil)
        #expect(site.state.withLock { $0.site.insulin } == 3 && site.state.withLock { $0.site.entries.count } == 250)
        #expect(site.state.withLock { $0.requests } == [.treatments, .entries, .entries, .entries])
        let again = try await uploader(at: minutes(130)).run(job(records))
        #expect(again.acceptedAt == minutes(120) && again.waiting == 0)
        #expect(site.state.withLock { $0.requests.count } == 4)
    }

    @Test func aFailureKeepsWhatWasAcceptedAndTheRestGoesNextTime() async throws {
        defer { try? file.remove() }
        site.state.withLock { $0.failsAfter = 2 }
        let report = try await uploader().run(job(records))
        #expect(report.failure == .offline && report.waiting == 150)
        // Each request is told of, the one that failed too, with what the site lacked before them.
        #expect(report.requests.map(\.collection) == [.treatments, .entries, .entries])
        #expect(report.requests.map(\.records) == [3, 100, 100])
        #expect(report.requests.map(\.failure) == [nil, nil, .offline])
        #expect(
            report.lacked == .init(treatments: 3, readings: 250, newestReading: minutes(249.0 / 5)))
        // The newest readings went first.
        #expect(site.state.withLock { $0.site.entries.keys.max() } == NightscoutTime.milliseconds(minutes(249.0 / 5)))
        site.state.withLock { $0.failsAfter = .max }
        #expect(try await uploader().run(job(records)).waiting == 0)
        #expect(site.state.withLock { $0.site.entries.count } == 250 && site.state.withLock { $0.site.insulin } == 3)
        // Three requests the first time, the refused one among them, and the two left.
        #expect(site.state.withLock { $0.requests.count } == 5)
    }

    @Test func aLostAnswerAddsNoInsulin() async throws {
        defer { try? file.remove() }
        site.state.withLock {
            $0.failsAfter = 0
            $0.losesAnswer = true
        }
        #expect(try await uploader().run(job(records)).failure == .offline)
        site.state.withLock { $0.failsAfter = .max }
        #expect(try await uploader().run(job(records)).failure == nil)
        #expect(site.state.withLock { $0.site.insulin } == 3)
    }

    @Test func aLedgerThatCantBeReadOrIsAnotherSitesCostsOnlyASecondSend() async throws {
        defer { try? file.remove() }
        try Data("not a ledger".utf8).write(to: file.url)
        #expect(try await uploader().run(job(records)).failure == nil)
        try file.save(SentLedger(site: "https://other.example"))
        #expect(try await uploader().run(job(records)).failure == nil)
        #expect(site.state.withLock { $0.site.insulin } == 3 && site.state.withLock { $0.site.entries.count } == 250)
    }

    @Test func whatCantBeNotedStopsTheUpload() async throws {
        let nowhere = SentLedgerFile(url: URL(fileURLWithPath: "/nowhere/ledger.json"))
        let uploader = NightscoutUploader(
            api: site, site: try NightscoutSite("https://example.com"), file: nowhere, clock: { t0 })
        #expect(await uploader.run(job(records)).failure == .notSaved)
        #expect(site.state.withLock { $0.requests.count } == 1)
    }

    @Test func aStoppedUploadSendsNoMore() async throws {
        defer { try? file.remove() }
        let uploader = try uploader()
        let job = job(records)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await uploader.run(job)
        }
        #expect(await task.value.failure == .cancelled)
        #expect(site.state.withLock { $0.requests.isEmpty })
    }

    @Test func aStatusGoesEveryFiveMinutesAtMost() async throws {
        defer { try? file.remove() }
        for (minute, count) in [(0.0, 1), (1, 1), (4.9, 1), (5, 2), (9, 2), (10, 3)] {
            _ = try await uploader(at: minutes(minute)).run(job(status: try status(at: minutes(minute))))
            #expect(site.state.withLock { $0.statuses } == count, "\(minute)")
        }
        // The phone's clock was set back an hour: the status isn't held for that hour.
        _ = try await uploader(at: minutes(-50)).run(job(status: try status(at: minutes(-50))))
        #expect(site.state.withLock { $0.statuses } == 4)
    }

    @Test func aProfileGoesOnlyWhenItChanges() async throws {
        defer { try? file.remove() }
        let utc = try #require(TimeZone(identifier: "Etc/UTC"))
        func profile(_ basal: Double, at minute: Double) throws -> NightscoutProfile {
            try NightscoutProfile(
                InsulinDeliveryProfile(
                    profileID: 0, name: "Day", insulinDurationMinutes: 300, carbEntryEnabled: true,
                    segments: [
                        .init(
                            startMinute: 0, basalUnitsPerHour: basal, carbRatio: 9, targetMgdl: 110,
                            insulinSensitivity: 45)
                    ], wallClockOffset: 0), timeZone: utc, from: minutes(minute))
        }
        for (basal, minute, count) in [(0.7, 0.0, 1), (0.7, 60, 1), (0.8, 61, 2), (0.7, 62, 3)] {
            _ = try await uploader().run(job(profile: try profile(basal, at: minute)))
            #expect(site.state.withLock { $0.profiles } == count, "\(minute)")
        }
    }

    // MARK: The sensor

    private func send(_ started: Date?, turnedOn: Date = t0) async throws {
        let builder = UploadBuilder(identity: identity, choices: everything(from: turnedOn))
        let job = UploadJob(builder: builder, history: nil, status: nil, profile: nil, sensorStarted: started)
        let report = try await uploader().run(job)
        #expect(report.failure == nil)
    }

    private var sensors: [String] {
        site.state.withLock { state in
            state.site.treatments.values.filter { $0["eventType"] as? String == "Sensor Change" }
                .compactMap { $0["created_at"] as? String }.sorted()
        }
    }

    /// Its time is read again and again, a little off, and the ledger can be lost.
    @Test func aSensorIsSentOnceThoughItStartedBeforeTheSwitch() async throws {
        defer { try? file.remove() }
        let started = t0.addingTimeInterval(-5 * 86_400)
        try await send(nil)
        #expect(sensors.isEmpty)
        for off in [0, 3, -40, 3600] as [TimeInterval] { try await send(started.addingTimeInterval(off)) }
        #expect(sensors == [NightscoutTime.text(started)] && site.state.withLock { $0.requests.count } == 1)
        try file.remove()
        try await send(started)
        #expect(sensors == [NightscoutTime.text(started)])
        // The pump's clock was set for another time zone, either way.
        for hours in [3, -9, 14] as [Double] { try await send(started.addingTimeInterval(hours * 3600)) }
        #expect(sensors == [NightscoutTime.text(started)])
        let next = started.addingTimeInterval(10 * 86_400)
        try await send(next)
        #expect(sensors == [NightscoutTime.text(started), NightscoutTime.text(next)])
    }
}

/// The basal stretch at the start of the week that is read.
@Suite struct WindowTests {
    /// A stop and a resume from before the window: only the newest of each kind is read back, the rate from t0 and
    /// the resume, and the stop between them isn't known.
    @Test func aStretchFromBeforeTheWindowBeginsAtTheLastChangeKnown() throws {
        let stopped = DeliveryChange(date: minutes(10), kind: .suspended, record: record(2))
        let resumed = DeliveryChange(date: minutes(25), kind: .resumed, record: record(3))
        let coverage = held(1...4, syncedAt: 41)
        let whole = builder().items(
            PumpRecords(deliveryChanges: [rate(0.8, at: 0, 1), stopped, resumed]), coverage: coverage)
        #expect(whole.count == 3)
        let later = builder().items(
            PumpRecords(deliveryChanges: [rate(0.8, at: 0, 1), resumed]), coverage: coverage, from: minutes(30))
        #expect(later == [try #require(whole.last)])
    }

    @Test func aRateOlderThanTheLedgersMemoryIsntSentEveryTime() throws {
        let items = builder().items(
            PumpRecords(deliveryChanges: [rate(0.8, at: 0, 1)]), coverage: held(1...1, syncedAt: 9))
        var ledger = SentLedger(site: "a")
        for batch in UploadBatch.batches(items) { try ledger.accepted(batch) }
        ledger.prune(before: minutes(600), keeping: items)
        #expect(try ledger.pending(items).isEmpty)
        ledger.prune(before: minutes(600))
        #expect(ledger.count == 0)
    }
}
