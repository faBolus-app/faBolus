import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

/// Each record as the site gets it: the fields a real Nightscout accepted, and the pump's own amounts.
@Suite struct RecordTests {
    private func fixture() throws -> [String: Any] {
        let url = try #require(
            Bundle.module.url(forResource: "accepted-requests", withExtension: "json", subdirectory: "Fixtures"))
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// Every field sent is one the test site was sent, of the same JSON type, under the same event type.
    private func expectAccepted(_ sent: [String: Any], as accepted: [String: Any]?, _ what: String) throws {
        let accepted = try #require(accepted, "\(what)")
        for (key, value) in sent {
            guard let known = accepted[key] else {
                Issue.record("\(what): \(key) was never tried on a site")
                continue
            }
            switch (value, known) {
            case (let a as [String: Any], let b as [String: Any]): try expectAccepted(a, as: b, "\(what).\(key)")
            case (is String, is String), (is NSNumber, is NSNumber), (is [Any], is [Any]): break
            default: Issue.record("\(what): \(key) has another type")
            }
        }
    }

    private let sample = PumpRecords(
        glucose: [.init(date: minutes(1), mgdl: 120, record: record(1))],
        boluses: [
            PumpBolus(
                date: minutes(2), units: 1.5, bolusId: 9,
                detail: BolusDetail(
                    bolusId: 9, automatic: false, carbGrams: 30, extended: true,
                    calculation: BolusCalculation(
                        glucose: 150, insulinOnBoard: 1, carbRatio: 9, correctionFactor: 45, targetMgdl: 110,
                        foodUnits: 3, correctionUnits: 0.5, totalUnits: 3.5, overridden: true,
                        correctionDeclined: false, fromPhone: false),
                    stopReason: .user),
                requestedUnits: 2, record: record(2))
        ],
        carbs: [CarbMarker(date: minutes(2), grams: 30, record: record(3))],
        deliveryChanges: [
            DeliveryChange(
                date: t0, kind: .basalRate, unitsPerHour: 0.8, source: .controlIQ, record: record(4)),
            DeliveryChange(date: minutes(20), kind: .suspended, stopReason: .alarm, record: record(5))
        ],
        equipmentChanges: EquipmentChange.Kind.allCases.enumerated().map { i, kind in
            EquipmentChange(date: minutes(3), kind: kind, units: i < 3 ? 1 : nil, record: record(UInt32(10 + i)))
        },
        markers: [
            PumpMarker(date: minutes(4), kind: .clockSet, movedBySeconds: 60, record: record(16)),
            PumpMarker(
                date: minutes(5), kind: .controlChange, control: .closedLoop, previousControl: .openLoop,
                record: record(20)),
            PumpMarker(date: minutes(8), kind: .autoBolusRejected, record: record(22)),
            PumpMarker(date: minutes(9), kind: .chargingStarted, record: record(23)),
            PumpMarker(date: minutes(10), kind: .chargingStopped, record: record(24)),
            PumpMarker(date: minutes(11), kind: .sleep, bySchedule: true, record: record(25)),
            PumpMarker(date: minutes(12), kind: .exercise, plannedMinutes: 30, record: record(26)),
            PumpMarker(date: minutes(13), kind: .normal, record: record(27))
        ],
        notices: [
            (5, .raised, 17), (5.5, .acknowledged, 18), (6, .cleared, 19)
        ].map { (minute: Double, step: PumpNotice.Step, sequence: UInt32) in
            PumpNotice(
                date: minutes(minute), kind: .alarm, number: 2, name: "Occlusion", step: step,
                record: record(sequence))
        } + [
            PumpNotice(
                date: minutes(7), kind: .alert, number: 0, name: "Low insulin", step: .raised, record: record(21)),
            PumpNotice(
                date: minutes(14), kind: .reminder, number: 2, name: "Site change reminder", step: .raised,
                record: record(28)),
            PumpNotice(
                date: minutes(15), kind: .reminder, number: 2, name: "Site change reminder", step: .snoozed,
                record: record(29))
        ])

    @Test func everyFieldSentIsOneARealSiteAccepted() throws {
        let fixture = try fixture()
        let accepted = try #require(fixture["treatments"] as? [[String: Any]])
        let items = builder().items(sample, coverage: held(1...29, syncedAt: 30))
        #expect(items.count == 23)
        for item in items {
            let sent = try object(item.body)
            guard let type = sent["eventType"] as? String else {
                try expectAccepted(sent, as: (fixture["entries"] as? [[String: Any]])?.first, "entry")
                continue
            }
            // Not sent to a real site yet. Its fields are those Nightscout's own form for one sends (careportal).
            if type == "Temporary Target" {
                #expect(
                    Set(sent.keys) == [
                        "identifier", "created_at", "eventType", "enteredBy", "duration", "targetTop", "targetBottom",
                        "units", "reason"
                    ])
                continue
            }
            let same = accepted.filter { $0["eventType"] as? String == type }
            #expect(!same.isEmpty, "\(type)")
            try expectAccepted(sent, as: same.reduce([:]) { $0.merging($1) { a, _ in a } }, type)
        }
    }

    @Test func aBolusIsWhatWasDelivered() throws {
        let item = try #require(builder().items(sample, coverage: nil).first { $0.kind == .bolus }?.treatment)
        #expect(item.insulin == 1.5 && item.programmed == 2)
        #expect(item.automatic == false && item.notes == "Extended")
        #expect(item.carbs == nil)
    }

    /// The bolus's own detail names its carbs too; only the carb record sends them.
    @Test func aCarbBolusGivesItsCarbsOnce() throws {
        let records = PumpRecords(
            boluses: [
                PumpBolus(
                    date: t0, units: 3, bolusId: 9, detail: BolusDetail(bolusId: 9, carbGrams: 30), record: record(1))
            ], carbs: [CarbMarker(date: t0, grams: 30, record: record(2))])
        var site = FakeSite(), ledger = SentLedger(site: "a")
        try sync(builder().items(records, coverage: nil), &ledger, &site)
        #expect(site.carbs == 30 && site.insulin == 3)
    }

    @Test func amountsLoseSinglePrecisionsNoise() {
        #expect(UploadBuilder.amount(Double(Float(2.35))) == 2.35)
        #expect(UploadBuilder.amount(.nan) == nil && UploadBuilder.amount(-1) == nil)
    }

    @Test(arguments: [(39, 39), (12, 39), (40, 40), (400, 400), (401, 401), (600, 401)])
    func aReadingOutsideTheRangeIsLowOrHigh(mgdl: Int, sent: Int) {
        #expect(NightscoutEntry(mgdl: mgdl, date: t0).mgdl == sent)
    }

    @Test func aReadingsTwoTimesAgreeToTheMillisecond() throws {
        for fraction in [0, 0.0004, 0.1234, 0.9996] {
            let sent = try object(NightscoutEntry(mgdl: 100, date: t0.addingTimeInterval(fraction)))
            let text = try #require(sent["dateString"] as? String)
            let parsed = try Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            #expect(Int((parsed.timeIntervalSince1970 * 1000).rounded()) == sent["date"] as? Int)
        }
    }

    @Test func nothingSentHoldsTheSerial() throws {
        for item in builder().items(sample, coverage: held(1...29, syncedAt: 30)) {
            #expect(!String(decoding: try UploadItem.encoder.encode(item.body), as: UTF8.self).contains("\(pumpA)"))
        }
    }

    // MARK: Identity

    @Test func aNameIsAUUIDThatOnlyTheRecordTheKindAndTheKeyDecide() throws {
        let name = identity.name(record(5), .bolus)
        #expect(UUID(uuidString: name) != nil && name == identity.name(record(5), .bolus))
        let other = try #require(RecordIdentity(key: Data(repeating: 8, count: 32)))
        let restarted = PumpRecordID(pump: pumpA, sequence: 5, pumpTime: 1)
        let names = [
            name, identity.name(record(5, pump: pumpB), .bolus), identity.name(record(6), .bolus),
            identity.name(restarted, .bolus), identity.name(record(5), .carbs), other.name(record(5), .bolus)
        ]
        #expect(Set(names).count == names.count)
        #expect(RecordIdentity(key: Data([1, 2])) == nil)
        let first = RecordIdentity.newKey(), second = RecordIdentity.newKey()
        #expect(first.count == RecordIdentity.keyLength && first != second)
    }

    // MARK: Status

    private func observed<T>(_ value: T, _ age: TimeInterval) -> Observed<T> {
        Observed(value, measuredAt: t0.addingTimeInterval(-age), receivedAt: t0.addingTimeInterval(-age))
    }

    @Test func theStatusHasTheAcceptedFieldsAndItsOldestValuesTime() throws {
        var state = PumpState()
        state.model = .tslimX2
        state.insulinOnBoard = observed(2.4, 30)
        state.reservoirUnits = observed(142, 60)
        state.battery = observed(PumpBattery(percent: 65, isCharging: nil), 90)
        state.basalDeliveryState = observed(.suspended, 10)
        state.bolusState = observed(.noBolus, 10)
        let status = try #require(NightscoutStatus(state, freshness: .standard, now: t0))
        #expect(status.at == t0.addingTimeInterval(-90))
        let accepted = try #require((fixture()["devicestatus"] as? [[String: Any]])?.first)
        try expectAccepted(object(status), as: accepted, "status")
        let pump = try #require(object(status)["pump"] as? [String: Any])
        #expect((pump["status"] as? [String: Any])?["suspended"] as? Bool == true)
    }

    @Test func aValuePastItsWindowIsLeftOutAndNothingRecentIsNoStatus() throws {
        var state = PumpState()
        state.insulinOnBoard = observed(2.4, 301)
        state.reservoirUnits = observed(142, 60)
        let status = try #require(NightscoutStatus(state, freshness: .standard, now: t0))
        let pump = try #require(object(status)["pump"] as? [String: Any])
        #expect(pump["iob"] == nil && pump["reservoir"] as? Double == 142)
        #expect(pump["status"] == nil && pump["battery"] == nil)
        state.reservoirUnits = observed(142, 3600)
        #expect(NightscoutStatus(state, freshness: .standard, now: t0) == nil)
    }

    // MARK: Profile

    private let zone = TimeZone(identifier: "America/Los_Angeles")!
    private func profile(offset: TimeInterval? = nil, ratio: Double? = 9, name: String = "Weekday")
        -> InsulinDeliveryProfile
    {
        InsulinDeliveryProfile(
            profileID: 1, name: name, insulinDurationMinutes: 300, carbEntryEnabled: true,
            segments: [
                .init(startMinute: 0, basalUnitsPerHour: 0.7, carbRatio: 9, targetMgdl: 110, insulinSensitivity: 45),
                .init(
                    startMinute: 390, basalUnitsPerHour: 0.95, carbRatio: ratio, targetMgdl: 110, insulinSensitivity: 40
                )
            ], wallClockOffset: offset ?? TimeInterval(zone.secondsFromGMT(for: t0)) + 45)
    }

    @Test func aProfileHasTheAcceptedFields() throws {
        var state = PumpState()
        state.maxBolusUnits = observed(15, 0)
        state.maxBasalUnitsPerHour = observed(3, 0)
        state.controlIQSettings = observed(
            ControlIQSettings(enabled: true, weight: 150, weightUnitRaw: 1, totalDailyInsulin: 40), 0)
        let sent = try object(NightscoutProfile(profile(), settings: .init(state), timeZone: zone, from: t0))
        let accepted = try #require((fixture()["profile"] as? [[String: Any]])?.first)
        try expectAccepted(sent, as: accepted, "profile")
        let store = try #require((sent["store"] as? [String: Any])?["Weekday"] as? [String: Any])
        #expect(store["dia"] as? Double == 5 && store["timezone"] as? String == "America/Los_Angeles")
        let basal = try #require(store["basal"] as? [[String: Any]])
        #expect(basal.map { $0["time"] as? String } == ["00:00", "06:30"])
        #expect(basal.map { $0["timeAsSeconds"] as? Int } == [0, 23_400])
    }

    @Test func aProfileThatWouldBeWrongIsRefused() {
        #expect(throws: NightscoutProfile.Problem.incomplete) {
            try NightscoutProfile(profile(ratio: nil), timeZone: zone, from: t0)
        }
        #expect(throws: NightscoutProfile.Problem.clocksDiffer) {
            try NightscoutProfile(profile(offset: 3600), timeZone: zone, from: t0)
        }
    }

    @Test func onlyAChangedProfileHasANewFingerprint() throws {
        let first = try NightscoutProfile(profile(), timeZone: zone, from: t0)
        #expect(try NightscoutProfile(profile(), timeZone: zone, from: minutes(60)).fingerprint == first.fingerprint)
        #expect(try NightscoutProfile(profile(ratio: 10), timeZone: zone, from: t0).fingerprint != first.fingerprint)
        #expect(
            try NightscoutProfile(profile(name: "Weekend"), timeZone: zone, from: t0).fingerprint != first.fingerprint)
    }
}
