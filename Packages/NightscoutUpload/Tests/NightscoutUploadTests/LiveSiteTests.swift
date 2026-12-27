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
        let check = try await SiteCheck.run(client)
        #expect(check.openToAnyone == false && check.snoozesAlarms == true)

        let identity = try #require(RecordIdentity(key: RecordIdentity.newKey()))
        var choices = UploadChoices()
        for choice in UploadChoices.Choice.allCases { choices.turnOn(choice, from: ago(600)) }
        let builder = UploadBuilder(identity: identity, choices: choices)
        let had = BolusCalculation(
            glucose: 182, insulinOnBoard: 1.25, carbRatio: 9, correctionFactor: 45, targetMgdl: 110, foodUnits: 3.3,
            correctionUnits: -0.2, totalUnits: 3.1, overridden: true, correctionDeclined: false, fromPhone: false)
        var records = PumpRecords(
            glucose: (0..<120).map { .init(date: ago(Double($0) * 5 + 1), mgdl: 110, record: id(1000 + UInt32($0))) },
            boluses: [
                // Two in one second, which a site before 15.0.7 would make one of.
                PumpBolus(
                    date: ago(90), units: 1.25, bolusId: 1, detail: BolusDetail(bolusId: 1, stopReason: .user),
                    requestedUnits: 2, record: id(10)),
                PumpBolus(date: ago(90), units: 0.5, bolusId: 2, detail: nil, record: id(11)),
                PumpBolus(
                    date: ago(30), units: 2, bolusId: 3, detail: BolusDetail(bolusId: 3, calculation: had),
                    record: id(12))
            ], carbs: [CarbMarker(date: ago(90), grams: 30, record: id(13))],
            deliveryChanges: [
                DeliveryChange(
                    date: ago(120), kind: .basalRate, unitsPerHour: 0.8, source: .controlIQ, record: id(1)),
                DeliveryChange(date: ago(60), kind: .suspended, stopReason: .alarm, record: id(14)),
                DeliveryChange(date: ago(45), kind: .resumed, record: id(15))
            ],
            equipmentChanges: [
                EquipmentChange(date: ago(200), kind: .cannulaFilled, units: 0.3, record: id(2)),
                EquipmentChange(date: ago(201), kind: .tubingFilled, units: 12.5, record: id(20)),
                EquipmentChange(date: ago(202), kind: .sensorStopped, record: id(21)),
                EquipmentChange(date: ago(203), kind: .sensorJoined, record: id(22))
            ],
            markers: [
                PumpMarker(date: ago(190), kind: .sleep, bySchedule: true, record: id(3)),
                PumpMarker(date: ago(130), kind: .normal, record: id(4)),
                PumpMarker(date: ago(80), kind: .fingerstick, mgdl: 104, record: id(16)),
                PumpMarker(date: ago(70), kind: .calibration, mgdl: 108, record: id(17)),
                PumpMarker(date: ago(65), kind: .clockSet, movedBySeconds: -3600, record: id(18)),
                PumpMarker(
                    date: ago(121), kind: .controlChange, control: .closedLoop, previousControl: .openLoop,
                    record: id(24)),
                PumpMarker(date: ago(119), kind: .autoBolusRejected, record: id(29)),
                PumpMarker(date: ago(118), kind: .chargingStarted, record: id(30)),
                PumpMarker(date: ago(117), kind: .chargingStopped, record: id(31))
            ],
            notices: [
                PumpNotice(date: ago(110), kind: .alarm, number: 2, name: "Occlusion", step: .raised, record: id(19)),
                PumpNotice(
                    date: ago(95), kind: .cgmAlert, number: 2, name: "High glucose", step: .raised, record: id(25)),
                PumpNotice(
                    date: ago(94), kind: .cgmAlert, number: 2, name: "High glucose", step: .acknowledged,
                    record: id(26)),
                PumpNotice(
                    date: ago(93), kind: .reminder, number: 2, name: "Site change reminder", step: .raised,
                    record: id(27)),
                PumpNotice(
                    date: ago(92), kind: .reminder, number: 2, name: "Site change reminder", step: .snoozed,
                    record: id(28))
            ])
        var state = PumpState()
        state.reservoirUnits = Observed(120, measuredAt: now, receivedAt: now)
        state.maxBolusUnits = Observed(15, measuredAt: now, receivedAt: now)
        state.controlIQSettings = Observed(
            ControlIQSettings(enabled: true, weight: 150, weightUnitRaw: 1, totalDailyInsulin: 40), measuredAt: now,
            receivedAt: now)
        state.battery = Observed(PumpBattery(percent: 65, isCharging: true), measuredAt: now, receivedAt: now)
        state.controlIQ = Observed(
            ControlIQStatus(isEnabled: true, activity: .sleep), measuredAt: now, receivedAt: now)
        state.cgmDisplay = Observed(PumpCGMDisplay(state: .noError, checkBG: false), measuredAt: now, receivedAt: now)
        state.profile = Observed(
            InsulinDeliveryProfile(
                profileID: 0, name: "Live \(pump)", insulinDurationMinutes: 300, carbEntryEnabled: true, segments: [],
                wallClockOffset: 0), measuredAt: now, receivedAt: now)
        let sensor = NightscoutSensor(
            state,
            details: .init(
                started: ago(3 * 1440), lastCalibration: ago(120), timeLeft: "< 5 hr", transmitterBattery: "OK",
                transmitterID: "8ABC12"), freshness: .standard, now: now)
        state.alertSnooze = Observed(PumpAlertSnooze(enabled: true, minutes: 10), measuredAt: now, receivedAt: now)
        state.sleepSchedules = Observed(
            [ControlIQSleepSchedule(enabled: true, days: 3, startMinutes: 1380, endMinutes: 420)], measuredAt: now,
            receivedAt: now)
        let status = try #require(
            NightscoutStatus(
                state, sendsMode: true, sensor: sensor, phone: PhoneBattery(level: 0.42, isCharging: true),
                freshness: .standard, now: now))
        let zone = try #require(TimeZone(identifier: "Etc/UTC"))
        let profile = try NightscoutProfile(
            InsulinDeliveryProfile(
                profileID: 0, name: "Live \(pump)", insulinDurationMinutes: 300, carbEntryEnabled: true,
                segments: [
                    .init(
                        startMinute: 0, basalUnitsPerHour: 0.8, carbRatio: 9, targetMgdl: 110, insulinSensitivity: 45)
                ], wallClockOffset: 0), settings: .init(state),
            others: ["Sick", "1.5x $day.", "Weekend"].enumerated().map { i, name in
                PersonalProfile(
                    profileID: i + 1, slot: i + 1, name: name, insulinDurationMinutes: 300, carbEntryEnabled: true,
                    segments: [
                        .init(
                            startMinute: 0, basalUnitsPerHour: 1, carbRatio: 8, targetMgdl: 110, insulinSensitivity: 40)
                    ])
            }, timeZone: zone, from: now)

        var arrows = ReadingArrows()
        func send() async throws {
            let coverage = UploadBuilder.Coverage(pump: pump, ranges: [1...2000], syncedAt: now)
            let uploader = NightscoutUploader(api: client, site: site, file: file, clock: { [now] in now })
            let report = await uploader.run(
                UploadJob(
                    builder: builder,
                    history: .init(records: records, coverage: coverage, start: ago(600), arrows: arrows),
                    status: status, profile: profile, pump: pump, sensorStarted: ago(3 * 1440)))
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
        // Three boluses, the carbs, three stretches of basal, the site change, two fingersticks, the time in Sleep and its target;
        // then the tubing, the sensor's stop and join, the clock, the alarm, the glucose alert and Control-IQ's change;
        // and the refused bolus, charging's start and end, and the reminder.
        var there = try await ours()
        #expect(there.count == 23 && insulin(there) == 3.75)
        func calculators() -> [NSDictionary] { there.compactMap { $0["calculator"] as? NSDictionary } }
        let calculator = try #require(calculators().first)
        #expect(calculator["correctionUnits"] as? Double == -0.2 && calculator["overridden"] as? Bool == true)
        #expect(there.compactMap { $0["carbs"] as? Double }.reduce(0, +) == 30)
        let target = try #require(there.first { $0["eventType"] as? String == "Temporary Target" })
        #expect(target["targetTop"] as? Double == 120 && target["targetBottom"] as? Double == 112.5)
        let sensors = try await held("treatments", "created_at", since: ago(3 * 1440 + 1))
            .filter { $0["eventType"] as? String == "Sensor Change" }
        #expect(sensors.contains { $0["created_at"] as? String == NightscoutTime.text(ago(3 * 1440)) })
        #expect(there.compactMap { $0["filledUnits"] as? Double }.sorted() == [0.3, 12.5])
        #expect(there.compactMap { $0["stopReason"] as? String }.sorted() == ["alarm", "user"])
        #expect(
            there.compactMap { ($0["modeStart"] as? [String: Any])?["startedBy"] as? String } == ["schedule"])
        #expect(
            there.compactMap { ($0["pumpNotice"] as? [String: Any])?["snoozedAt"] as? String }
                == [NightscoutTime.text(ago(92))])
        #expect(there.compactMap { $0["movedBySeconds"] as? Int } == [-3600])
        #expect(there.compactMap { $0["rateSource"] as? String } == ["controlIQ", "controlIQ"])
        #expect(there.compactMap { ($0["controlIQChange"] as? [String: Any])?["state"] as? String } == ["closedLoop"])
        #expect(
            there.compactMap { ($0["pumpNotice"] as? [String: Any])?["acknowledgedAt"] as? String }
                == [NightscoutTime.text(ago(94))])
        let settings = try await held("profile", "startDate", since: ago(1)).compactMap {
            $0["pumpSettings"] as? [String: Any]
        }
        #expect(settings.contains { ($0["controlIQ"] as? [String: Any])?["weight"] as? Int == 150 })
        #expect(settings.contains { ($0["sleepSchedules"] as? [[String: Any]])?.first?["from"] as? String == "23:00" })
        let stored = try await held("profile", "startDate", since: ago(1)).first {
            $0["defaultProfile"] as? String == "Live \(pump)"
        }
        #expect((stored?["store"] as? [String: Any])?.count == 4, "\(stored ?? [:])")
        let kept = try #require(try await held("devicestatus", "created_at", since: ago(1)).first)
        #expect(((kept["pump"] as? [String: Any])?["extended"] as? [String: Any])?["Mode"] as? String == "Sleep")
        #expect((kept["uploader"] as? [String: Any])?["battery"] as? Int == 42 && kept["isCharging"] as? Bool == true)
        #expect((kept["xdripjs"] as? [String: Any])?["txId"] as? String == "8ABC12")
        let readings = try await held("entries", "date", since: ago(700)).count
        #expect(readings >= 120)

        // The ledger is lost: everything goes again, and nothing is added but the profile and the status.
        try file.remove()
        try await send()
        there = try await ours()
        #expect(there.count == 23 && insulin(there) == 3.75)
        #expect(try await held("entries", "date", since: ago(700)).count == readings)

        // The automatic flag arrives late, and corrects the bolus in place.
        records.boluses[2] = PumpBolus(
            date: ago(30), units: 2, bolusId: 3, detail: BolusDetail(bolusId: 3, automatic: true), record: id(12))
        // So does the end of the alarm.
        records.notices.append(
            PumpNotice(date: ago(100), kind: .alarm, number: 2, name: "Occlusion", step: .cleared, record: id(23)))
        // So does the newest reading's arrow, and it adds no reading. Sent again without one, it keeps it.
        arrows.note(.rising, for: ago(1), now: now)
        try await send()
        there = try await ours()
        #expect(there.count == 23 && insulin(there) == 3.75)
        // The site gives every treatment an insulin, null for most.
        let given = there.filter { $0["insulin"] is Double }
        #expect(given.compactMap { $0["automatic"] as? Bool } == [true], "\(given)")
        // An automatic bolus has no calculator behind it, so what was sent for it is gone.
        #expect(calculators().isEmpty)
        let alarm = try #require(
            there.compactMap { $0["pumpNotice"] as? [String: Any] }.first { $0["kind"] as? String == "alarm" })
        #expect(alarm["clearedAt"] as? String == NightscoutTime.text(ago(100)))
        for _ in 0..<2 {
            let entries = try await held("entries", "date", since: ago(700))
            #expect(entries.count == readings)
            #expect(entries.compactMap { $0["direction"] as? String } == ["FortyFiveUp"])
            arrows = ReadingArrows()
            try file.remove()
            try await send()
        }
        // Read back as a fill does, the site has the insulin once, and each record under its name.
        let read = try await SiteRecords.read(client, from: ago(700), to: now.addingTimeInterval(86_400))
        let doses = read.treatments.filter { $0.insulin != 0 }
        #expect(abs(doses.reduce(0) { $0 + $1.insulin } - 3.75) < 0.001 && doses.allSatisfy { $0.identifier != nil })
        #expect(read.treatments.contains { $0.isBasal && $0.end > $0.date } && read.readings.count == readings)
        #expect(try await held("devicestatus", "created_at", since: ago(1)).isEmpty == false)
    }

    @Test func aTokenThatIsntTheSitesIsRefused() async throws {
        let wrong = NightscoutClient(site: site, token: try #require(NightscoutToken("nobody-0000000000000000")))
        await #expect(throws: NightscoutFailure.refused) { try await wrong.status() }
    }
}
