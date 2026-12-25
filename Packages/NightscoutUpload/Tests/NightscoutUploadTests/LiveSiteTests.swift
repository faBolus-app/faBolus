import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

private let environment = ProcessInfo.processInfo.environment

/// The real client against a real Nightscout on this Mac, holding made-up data only. Runs only when
/// `FABOLUS_NIGHTSCOUT_URL` and `FABOLUS_NIGHTSCOUT_TOKEN` name one.
@Suite(.enabled(if: environment["FABOLUS_NIGHTSCOUT_URL"] != nil), .serialized) struct LiveSiteTests {
    let site: NightscoutSite
    let token: NightscoutToken
    /// New for each run, so a run finds none of an earlier one's records.
    let pump = UInt32.random(in: 1...UInt32.max)
    let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970).rounded(.down))
    let file = SentLedgerFile(
        url: FileManager.default.temporaryDirectory.appendingPathComponent("ns-live-\(UUID().uuidString).json"))

    init() throws {
        site = try NightscoutSite(environment["FABOLUS_NIGHTSCOUT_URL"] ?? "")
        try #require(["127.0.0.1", "localhost"].contains(site.host), "only a site on this Mac: this test writes to it")
        token = try #require(NightscoutToken(environment["FABOLUS_NIGHTSCOUT_TOKEN"] ?? ""))
    }

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
    private func id(_ sequence: UInt32) -> PumpRecordID {
        PumpRecordID(pump: pump, sequence: sequence, pumpTime: 600_000_000 + sequence)
    }

    private func held(_ collection: String, _ field: String, since: Date) async throws -> [[String: Any]] {
        let value: Any = field == "date" ? NightscoutTime.milliseconds(since) : NightscoutTime.text(since)
        var request = URLRequest(
            url: try #require(
                site.url(
                    "\(collection).json",
                    query: [
                        .init(name: "count", value: "5000"), .init(name: "find[\(field)][$gte]", value: "\(value)")
                    ])))
        request.setValue(token.value, forHTTPHeaderField: "api-secret")
        // Nightscout says "not modified" by the records' own dates, so a cached answer would hide a corrected one.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, _) = try await URLSession.shared.data(for: request)
        return try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    @Test func aRealSiteTakesEverythingOnceHoweverOftenItIsSent() async throws {
        defer { try? file.remove() }
        let client = NightscoutClient(site: site, token: token)
        let check = try await SiteCheck.run(client, now: now)
        #expect(check.openToAnyone == false)

        let identity = try #require(RecordIdentity(key: RecordIdentity.newKey()))
        var choices = UploadChoices()
        for choice in UploadChoices.Choice.allCases { choices.turnOn(choice, from: ago(600)) }
        let builder = UploadBuilder(identity: identity, choices: choices)
        var records = PumpRecords(
            glucose: (0..<120).map { .init(date: ago(Double($0) * 5 + 1), mgdl: 110, record: id(1000 + UInt32($0))) },
            boluses: [
                // Two in one second, which a site before 15.0.7 would make one of.
                PumpBolus(date: ago(90), units: 1.25, bolusId: 1, detail: nil, record: id(10)),
                PumpBolus(date: ago(90), units: 0.5, bolusId: 2, detail: nil, record: id(11)),
                PumpBolus(date: ago(30), units: 2, bolusId: 3, detail: nil, record: id(12))
            ], carbs: [CarbMarker(date: ago(90), grams: 30, record: id(13))],
            deliveryChanges: [
                DeliveryChange(date: ago(120), kind: .basalRate, unitsPerHour: 0.8, record: id(1)),
                DeliveryChange(date: ago(60), kind: .suspended, record: id(14)),
                DeliveryChange(date: ago(45), kind: .resumed, record: id(15))
            ], equipmentChanges: [EquipmentChange(date: ago(200), kind: .cannulaFilled, record: id(2))],
            markers: [
                PumpMarker(date: ago(190), kind: .sleep, record: id(3)),
                PumpMarker(date: ago(130), kind: .normal, record: id(4)),
                PumpMarker(date: ago(80), kind: .fingerstick, mgdl: 104, record: id(16)),
                PumpMarker(date: ago(70), kind: .calibration, mgdl: 108, record: id(17))
            ])
        var state = PumpState()
        state.reservoirUnits = Observed(120, measuredAt: now, receivedAt: now)
        let status = try #require(NightscoutStatus(state, freshness: .standard, now: now))
        let zone = try #require(TimeZone(identifier: "Etc/UTC"))
        let profile = try NightscoutProfile(
            InsulinDeliveryProfile(
                profileID: 0, name: "Live \(pump)", insulinDurationMinutes: 300, carbEntryEnabled: true,
                segments: [
                    .init(
                        startMinute: 0, basalUnitsPerHour: 0.8, carbRatio: 9, targetMgdl: 110, insulinSensitivity: 45)
                ], wallClockOffset: 0), timeZone: zone, from: now)

        var arrows = ReadingArrows()
        func send() async throws {
            let coverage = UploadBuilder.Coverage(pump: pump, ranges: [1...2000], syncedAt: now)
            let uploader = NightscoutUploader(api: client, site: site, file: file, clock: { [now] in now })
            let report = await uploader.run(
                UploadJob(
                    builder: builder,
                    history: .init(records: records, coverage: coverage, start: ago(600), arrows: arrows),
                    status: status, profile: profile))
            #expect(report.failure == nil && report.waiting == 0)
        }
        func ours() async throws -> [[String: Any]] {
            let names = Set(
                builder.items(
                    records, coverage: .init(pump: pump, ranges: [1...2000], syncedAt: now), from: ago(600)
                ).map(\.name))
            return try await held("treatments", "created_at", since: ago(700)).filter {
                names.contains($0["identifier"] as? String ?? "")
            }
        }
        func insulin(_ list: [[String: Any]]) -> Double { list.reduce(0) { $0 + ($1["insulin"] as? Double ?? 0) } }

        try await send()
        // Three boluses, the carbs, three stretches of basal, the site change, two fingersticks and the time in Sleep.
        var there = try await ours()
        #expect(there.count == 11 && insulin(there) == 3.75)
        let readings = try await held("entries", "date", since: ago(700)).count
        #expect(readings >= 120)

        // The ledger is lost: everything goes again, and nothing is added but the profile and the status.
        try file.remove()
        try await send()
        there = try await ours()
        #expect(there.count == 11 && insulin(there) == 3.75)
        #expect(try await held("entries", "date", since: ago(700)).count == readings)

        // The automatic flag arrives late, and corrects the bolus in place.
        records.boluses[2] = PumpBolus(
            date: ago(30), units: 2, bolusId: 3, detail: BolusDetail(bolusId: 3, automatic: true), record: id(12))
        // So does the newest reading's arrow, and it adds no reading. Sent again without one, it keeps it.
        arrows.note(.rising, for: ago(1), now: now)
        try await send()
        there = try await ours()
        #expect(there.count == 11 && insulin(there) == 3.75)
        #expect(there.compactMap { $0["automatic"] as? Bool } == [true], "\(there)")
        for _ in 0..<2 {
            let entries = try await held("entries", "date", since: ago(700))
            #expect(entries.count == readings)
            #expect(entries.compactMap { $0["direction"] as? String } == ["FortyFiveUp"])
            arrows = ReadingArrows()
            try file.remove()
            try await send()
        }
        #expect(try await client.holdsOwnRecords(after: ago(100)))
        #expect(try await client.holdsOwnReadings(after: ago(100)))
        #expect(try await client.holdsOwnReadings(after: now.addingTimeInterval(3600)) == false)
        #expect(try await held("devicestatus", "created_at", since: ago(1)).isEmpty == false)
    }

    @Test func aTokenThatIsntTheSitesIsRefused() async throws {
        let wrong = NightscoutClient(site: site, token: try #require(NightscoutToken("nobody-0000000000000000")))
        await #expect(throws: NightscoutFailure.refused) { try await wrong.version() }
    }
}
