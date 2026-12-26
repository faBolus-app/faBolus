import Foundation
import Synchronization
import Testing
import faBolusCore

@testable import NightscoutUpload

/// Sending days the site lacks, beside whatever others have put there.
@Suite struct FillTests {
    let site = MemorySite()
    let file = SentLedgerFile(
        url: FileManager.default.temporaryDirectory.appendingPathComponent("ns-fill-\(UUID().uuidString).json"))
    /// The pump was read here, and the fill goes back two days before `t0`.
    let readAt = minutes(600)
    let start = minutes(-2880)

    struct Dose {
        var minute: Double
        var units: Double
        var id: Int
        var sequence: UInt32
        /// How long it took.
        var lasted = 2.0
    }

    /// Six boluses a day from three days before `t0` until the read, a new rate every hour, and what else is given.
    static let doses: [Dose] = (0..<20).map { i in
        Dose(minute: Double(i) * 240 - 4310, units: 1 + Double(i) / 10, id: 100 + i, sequence: 1000 + UInt32(i) * 40)
    }

    func source(
        _ doses: [Dose] = doses, pump: UInt32 = pumpA, more: PumpRecords = PumpRecords(), lostTrack: Bool = false,
        reaches: Double = -4400
    ) -> FillSource {
        var records = more, begun: [PumpRecordID: Date] = [:]
        for dose in doses {
            let id = record(dose.sequence, pump: pump)
            records.boluses.append(
                PumpBolus(
                    date: minutes(dose.minute), units: dose.units, bolusId: dose.id, detail: nil,
                    requestedUnits: dose.units, record: id))
            begun[id] = minutes(dose.minute - dose.lasted)
        }
        for hour in 0..<84 {
            let change = DeliveryChange(
                date: minutes(Double(hour) * 60 - 4390), kind: .basalRate,
                unitsPerHour: hour.isMultiple(of: 2) ? 0.8 : 1.2,
                record: record(1005 + UInt32(hour) * 10, pump: pump))
            records.deliveryChanges.append(change)
        }
        records.boluses.sort { $0.date < $1.date }
        let all = records.boluses.compactMap(\.record) + records.deliveryChanges.compactMap(\.record)
        return FillSource(
            pump: pump, records: records, all: all, begun: begun, ranges: [1...5000], reaches: minutes(reaches),
            lostTrack: lostTrack, readAt: readAt)
    }

    func uploader() throws -> NightscoutUploader {
        let now = readAt
        return NightscoutUploader(
            api: site, site: try NightscoutSite("https://example.com"), file: file, clock: { now })
    }

    /// Every switch turned on as the pump was read, unless told otherwise.
    func turnedOnNow(_ choices: UploadChoices? = nil) -> UploadBuilder { builder(choices ?? everything(from: readAt)) }

    @discardableResult
    func fill(_ source: FillSource? = nil, _ choices: UploadChoices? = nil) async throws -> FillPlan {
        let uploader = try uploader()
        let plan = try await uploader.planFill(
            source ?? self.source(), from: start, window: 7 * 86_400, builder: turnedOnNow(choices))
        try await uploader.sendFill(plan.items) { _ in }
        return plan
    }

    /// Another app's records of the pump's, up to a minute, as the pump had them or `off` by some minutes.
    func add(_ doses: [Dose] = doses, until end: Double, off: Double = 0, basal: Bool = true) throws {
        var list: [[String: Any]] = doses.filter { $0.minute <= end }.map {
            [
                "identifier": "other-\($0.id)", "eventType": "Correction Bolus", "insulin": $0.units,
                "created_at": NightscoutTime.text(minutes($0.minute + off)), "enteredBy": "another"
            ]
        }
        if basal {
            list += stride(from: -4390, to: end, by: 60).map { from in
                [
                    "identifier": "other-basal-\(from)", "eventType": "Temp Basal", "absolute": 0.8,
                    "duration": min(60, end - from), "created_at": NightscoutTime.text(minutes(from + off))
                ]
            }
        }
        try put(list)
    }

    func put(_ list: [[String: Any]]) throws {
        let body = try JSONSerialization.data(withJSONObject: list)
        try site.state.withLock { try $0.site.take(body, to: .treatments) }
    }

    var insulin: Double { site.state.withLock { $0.site.insulin } }
    func total(from: Double = -2880, to: Double = 600) -> Double {
        Self.doses.filter { $0.minute >= from && $0.minute <= to }.reduce(0) { $0 + $1.units }
    }
    /// The stretches of basal on the site, oldest first.
    func basal() async throws -> [SiteTreatment] {
        try await site.treatments(from: .distantPast, to: .distantFuture).filter(\.isBasal).sorted { $0.date < $1.date }
    }
    func overlaps(_ basal: [SiteTreatment]) -> Bool {
        zip(basal, basal.dropFirst()).contains { $1.date.timeIntervalSince($0.end) < -1 }
    }

    // MARK: Nobody else's

    @Test func anEmptySiteGetsAllOfItOnce() async throws {
        let more = PumpRecords(
            glucose: [.init(date: minutes(-100), mgdl: 120, record: record(4001))],
            carbs: [CarbMarker(date: minutes(-50), grams: 40, record: record(4002))],
            equipmentChanges: [
                EquipmentChange(date: minutes(-60), kind: .cannulaFilled, units: 0.3, record: record(4003))
            ])
        let plan = try await fill(source(more: more))
        #expect(plan.leftOut.isEmpty && abs(insulin - total()) < 0.001)
        #expect(plan.count([.equipment]) == 1 && plan.count([.glucose]) == 1 && plan.count([.carbs]) == 1)
        #expect(plan.items.allSatisfy { $0.date >= start })
        let held = try await basal()
        #expect(!overlaps(held) && held.first?.date == start)
        // Nothing is left for another, whatever this phone remembers.
        try file.remove()
        #expect(try await fill(source(more: more)).items.isEmpty)
        #expect(abs(insulin - total()) < 0.001)
    }

    @Test func onlyWhatIsTurnedOnIsSent() async throws {
        var choices = UploadChoices()
        choices.turnOn(.statusAndChanges, from: readAt)
        let more = PumpRecords(
            equipmentChanges: [EquipmentChange(date: minutes(-60), kind: .cannulaFilled, record: record(4003))])
        #expect(try await fill(source(more: more), choices).items.map(\.kind) == [.equipment])
        #expect(insulin == 0)
    }

    /// The user's own case: a rate that ran when its switch was turned on keeps its name, and gets its beginning.
    @Test func aRateCutByItsSwitchIsMadeWhole() async throws {
        let source = source()
        let choices = everything(from: minutes(100))
        let uploader = try uploader()
        _ = await uploader.run(
            UploadJob(
                builder: builder(choices),
                history: .init(
                    records: source.records, coverage: .init(pump: pumpA, ranges: source.ranges, syncedAt: readAt),
                    start: minutes(100)), status: nil, profile: nil))
        let before = try await basal()
        #expect(before.first?.date == minutes(100))
        let plan = try await uploader.planFill(source, from: start, window: 7 * 86_400, builder: builder(choices))
        try await uploader.sendFill(plan.items) { _ in }
        let after = try await basal()
        #expect(
            !overlaps(after) && after.contains { $0.identifier == before.first?.identifier && $0.date < minutes(100) })
        #expect(zip(after, after.dropFirst()).allSatisfy { abs($1.date.timeIntervalSince($0.end)) < 1 })
        #expect(abs(insulin - total()) < 0.001)
        // The next routine upload doesn't cut it again.
        let report = await uploader.run(
            UploadJob(
                builder: builder(choices),
                history: .init(
                    records: source.records, coverage: .init(pump: pumpA, ranges: source.ranges, syncedAt: readAt),
                    start: minutes(100)), status: nil, profile: nil))
        #expect(report.failure == nil)
        #expect(try await basal() == after)
    }

    /// The regular upload may have cut the same rate into pieces under names of their own.
    @Test func basalOfOursUnderOtherNamesIsntDrawnOver() async throws {
        let identity = identity
        // Named by a record in the middle of the stretch that runs from -10 to 50.
        let name = identity.name(record(4500), .basal)
        try put([
            [
                "identifier": name, "eventType": "Temp Basal", "absolute": 0.8, "duration": 25,
                "created_at": NightscoutTime.text(minutes(10)), "enteredBy": nightscoutAuthor
            ]
        ])
        var source = source()
        source = FillSource(
            pump: pumpA, records: source.records, all: source.all + [record(4500)], begun: source.begun,
            ranges: source.ranges, reaches: source.reaches, readAt: readAt)
        let plan = try await fill(source)
        // It runs from -10 to 50, with 25 minutes of it there from 10 on: the longer end goes, and the other is named.
        #expect(plan.leftOut == [.init(from: minutes(35), to: minutes(50), reason: .restOfRate, missing: [])])
        #expect(!overlaps(try await basal()))
    }

    /// The regular upload goes on with a rate still running, under a name that may be another.
    @Test func noBasalGoesPastTheTimeThePumpWasRead() async throws {
        let plan = try await fill()
        #expect(plan.items.filter { $0.kind == .basal }.map(\.end).max() == readAt)
    }

    /// What the regular upload sends by itself is left to it: it may still send some of it, cut in other pieces.
    @Test func basalOfTheRegularUploadsTimeIsLeftToIt() async throws {
        let plan = try await fill(source(), everything(from: minutes(-1000)))
        #expect(plan.items.filter { $0.kind == .basal }.map(\.end).max() == minutes(-1000))
        // Boluses have one name, whoever sends them.
        #expect(abs(insulin - total()) < 0.001 && plan.leftOut.isEmpty)
    }

    /// One rate for days, and something of another source in the middle.
    @Test func theRestOfARateCutInTwoIsNamed() async throws {
        let one = PumpRecords(
            deliveryChanges: [
                DeliveryChange(date: minutes(-4390), kind: .basalRate, unitsPerHour: 0.8, record: record(2))
            ])
        let source = FillSource(
            pump: pumpA, records: one, all: [record(2)], begun: [:], ranges: [1...5000], reaches: minutes(-4390),
            readAt: readAt)
        try put([["eventType": "Meal Bolus", "carbs": 25, "created_at": NightscoutTime.text(minutes(-1200))]])
        let plan = try await fill(source)
        #expect(plan.count([.basal]) == 1 && plan.items.first?.date == minutes(250) && plan.items.first?.end == readAt)
        #expect(plan.leftOut.map(\.reason) == [.restOfRate, .doesNotMatch])
        #expect(plan.leftOut.first?.from == start && plan.leftOut.first?.to == minutes(-2650))
    }

    /// A rate that goes on into the regular upload's time, which lacked some of its records as the fill was made. Once it
    /// has them, it must not draw the rate back over the other source from where the fill began it.
    @Test func theRegularUploadGoesOnFromAFilledRateOnlyWithoutAGap() async throws {
        let one = PumpRecords(
            deliveryChanges: [
                DeliveryChange(date: minutes(-4390), kind: .basalRate, unitsPerHour: 0.8, record: record(2))
            ])
        let source = FillSource(
            pump: pumpA, records: one, all: [record(2)], begun: [:], ranges: [1...5000], reaches: minutes(-4390),
            readAt: readAt)
        try put([
            [
                "identifier": "other", "eventType": "Temp Basal", "absolute": 0.8, "duration": 100,
                "created_at": NightscoutTime.text(minutes(-1200))
            ]
        ])
        let choices = everything(from: minutes(500)), uploader = try uploader()
        let plan = try await uploader.planFill(source, from: start, window: 7 * 86_400, builder: builder(choices))
        #expect(plan.items.map(\.date) == [minutes(350)] && plan.items.map(\.end) == [minutes(500)])
        #expect(plan.leftOut.first?.reason == .restOfRate && plan.leftOut.first?.from == start)
        try await uploader.sendFill(plan.items) { _ in }
        let report = await uploader.run(
            UploadJob(
                builder: builder(choices),
                history: .init(
                    records: one, coverage: .init(pump: pumpA, ranges: source.ranges, syncedAt: readAt),
                    start: minutes(500)), status: nil, profile: nil))
        #expect(report.failure == nil)
        let after = try await basal()
        #expect(!overlaps(after))
        #expect(after.last?.date == minutes(350) && after.last?.end ?? t0 > readAt)
    }

    /// Where such a rate reaches the regular upload's time inside another source's, none of it goes.
    @Test func aRateThatGoesOnUnderAnotherSourceIsLeft() async throws {
        let one = PumpRecords(
            deliveryChanges: [
                DeliveryChange(date: minutes(-4390), kind: .basalRate, unitsPerHour: 0.8, record: record(2))
            ])
        let source = FillSource(
            pump: pumpA, records: one, all: [record(2)], begun: [:], ranges: [1...5000], reaches: minutes(-4390),
            readAt: readAt)
        try put([
            [
                "identifier": "other", "eventType": "Temp Basal", "absolute": 0.8, "duration": 100,
                "created_at": NightscoutTime.text(minutes(100))
            ]
        ])
        let plan = try await fill(source, everything(from: minutes(500)))
        #expect(plan.items.isEmpty)
        #expect(plan.leftOut.map(\.reason) == [.restOfRate, .doesNotMatch] && plan.leftOut.first?.from == start)
    }

    // MARK: Another source

    /// It began long before the days that are filled, and still ran in them.
    @Test func aLongRateFromBeforeCounts() async throws {
        try put([
            [
                "identifier": "other", "eventType": "Temp Basal", "absolute": 0.8, "duration": 3000,
                "created_at": NightscoutTime.text(minutes(-5000))
            ]
        ])
        let plan = try await fill()
        #expect(plan.leftOut.first?.from == start)
        #expect(!overlaps(try await basal()) && plan.items.allSatisfy { $0.date > minutes(-2000) })
    }

    /// An import of everything before a time, under names of its own.
    @Test func anImportIsNeverSentOver() async throws {
        try add(until: 100)
        let plan = try await fill()
        #expect(plan.leftOut.count == 1 && plan.leftOut.first?.reason == .otherSource)
        #expect(plan.leftOut.first?.to == minutes(110) && plan.leftOut.first?.from == start)
        #expect(plan.items.allSatisfy { $0.date >= minutes(110) } && plan.count([.basal]) > 5)
        #expect(abs(insulin - total(from: -5000)) < 0.001)
        #expect(!overlaps(try await basal()))
    }

    /// Its times are off by an hour, so where it ends can't be told: the bolus after may be its last one.
    @Test(arguments: [-60.0, 60]) func oneWhoseTimesDontMatchLeavesOutADayMore(_ off: Double) async throws {
        try add(until: -1500, off: off)
        let plan = try await fill()
        #expect(plan.leftOut.first?.reason == .doesNotMatch)
        #expect(plan.items.allSatisfy { $0.date > minutes(-1500 + off + 1440) })
        #expect(plan.count([.bolus]) > 0)
    }

    /// Before the fill's start another pump was used, so what the site has there can't match. That says nothing of its end.
    @Test func anotherPumpsDaysBeforeTheStartDontMatter() async throws {
        try add(until: 100)
        let plan = try await fill(source(Self.doses.filter { $0.minute > -1500 }, reaches: -1500))
        #expect(plan.leftOut.map(\.reason).sorted { $0.rawValue < $1.rawValue } == [.notFromPump, .otherSource])
        #expect(Set(plan.leftOut.map(\.id)).count == 2)
        #expect(plan.items.allSatisfy { $0.date >= minutes(110) } && plan.count([.bolus]) > 0)
    }

    @Test func carbsTypedOnTheSiteLeaveOutTheDayAround() async throws {
        try put([
            [
                "eventType": "Meal Bolus", "carbs": 25, "created_at": NightscoutTime.text(minutes(-1000)),
                "enteredBy": "me"
            ]
        ])
        let plan = try await fill()
        #expect(plan.leftOut.map(\.reason) == [.doesNotMatch])
        #expect(plan.items.allSatisfy { $0.end <= minutes(-2450) || $0.date >= minutes(450) })
        // It says what the pump has there and the site doesn't.
        #expect(plan.leftOut.first?.missing.count == Self.doses.count { $0.minute > -2450 && $0.minute < 450 })
    }

    /// The same phone app on another phone, whose names are others.
    @Test func anotherPhonesRecordsCountAsAnotherSource() async throws {
        let other = try #require(RecordIdentity(key: Data(repeating: 9, count: RecordIdentity.keyLength)))
        let built = UploadBuilder(identity: other, choices: everything(from: start)).items(
            source().records, coverage: .init(pump: pumpA, ranges: [1...5000], syncedAt: readAt), from: start)
        for batch in UploadBatch.batches(built) { try site.state.withLock { try $0.site.take(batch) } }
        let before = insulin
        let plan = try await fill()
        #expect(plan.items.isEmpty && insulin == before)
    }

    /// One that began before the other source ended and was done after may be the other's last.
    @Test func aBolusAcrossTheEndIsLeftOutAndNamed() async throws {
        var doses = Self.doses
        doses.append(Dose(minute: 330, units: 3.3, id: 300, sequence: 3001, lasted: 300))
        doses.append(Dose(minute: 105, units: 0.7, id: 301, sequence: 3002, lasted: 1))
        try add(until: 100)
        let before = insulin
        let plan = try await fill(source(doses))
        let sent = plan.items.compactMap(\.treatment?.insulin)
        #expect(!sent.contains(3.3) && !sent.contains(0.7))
        #expect(
            plan.leftOut.first?.missing == [
                .init(date: minutes(105), units: 0.7, grams: nil), .init(date: minutes(330), units: 3.3, grams: nil)
            ])
        #expect(abs(insulin - before - total(from: 110)) < 0.001)
    }

    /// Something entered since the preview is found by the look taken before sending.
    @Test func whatCameSinceThePreviewCounts() async throws {
        let uploader = try uploader()
        #expect(
            try await uploader.planFill(source(), from: start, window: 7 * 86_400, builder: turnedOnNow()).count([
                .bolus
            ]) > 10)
        try add(until: 600)
        #expect(
            try await uploader.planFill(source(), from: start, window: 7 * 86_400, builder: turnedOnNow()).items.isEmpty
        )
    }

    @Test func aSiteThatCantBeReadGetsNothing() async throws {
        for failure in [NightscoutFailure.unclear, .refused, .timedOut] {
            site.state.withLock { $0.readFailure = failure }
            await #expect(throws: failure) { try await fill() }
        }
        #expect(site.state.withLock { $0.requests.isEmpty })
    }

    // MARK: Stopped and gone on with

    @Test(arguments: [false, true]) func oneCutShortGoesOnWithoutADouble(_ losesAnswer: Bool) async throws {
        let more = PumpRecords(
            glucose: (0..<250).map {
                .init(date: minutes(Double($0) * -10), mgdl: 110, record: record(6000 + UInt32($0)))
            })
        site.state.withLock {
            $0.failsAfter = 2
            $0.losesAnswer = losesAnswer
        }
        await #expect(throws: NightscoutFailure.offline) { try await fill(source(more: more)) }
        site.state.withLock { $0.failsAfter = .max }
        let rest = try await fill(source(more: more))
        #expect(!rest.items.isEmpty)
        #expect(abs(insulin - total()) < 0.001 && site.state.withLock { $0.site.entries.count } == 250)
        #expect(!overlaps(try await basal()))
    }

    // MARK: Two pumps

    /// The day another pump was used is on the site under this phone's names. The two number their boluses alike.
    @Test func anotherPumpWithTheSameNumbersIsNotThisOne() async throws {
        let old = Self.doses.filter { $0.minute <= -1000 }
        let first = source(old, pump: pumpB)
        let new = Self.doses.filter { $0.minute > -1000 }.enumerated().map { i, dose in
            Dose(minute: dose.minute, units: dose.units, id: old[i].id, sequence: old[i].sequence)
        }
        // The regular upload sent them, and this phone still knows.
        let uploader = try uploader()
        _ = await uploader.run(
            UploadJob(
                builder: builder(everything(from: minutes(-5000))),
                history: .init(
                    records: PumpRecords(boluses: first.records.boluses), coverage: nil, start: minutes(-5000)),
                status: nil, profile: nil))
        let plan = try await uploader.planFill(
            source(new, reaches: -1000), from: start, window: 7 * 86_400, builder: turnedOnNow())
        try await uploader.sendFill(plan.items) { _ in }
        #expect(plan.count([.bolus]) == new.count)
        #expect(abs(insulin - Self.doses.reduce(0) { $0 + $1.units }) < 0.001)
        #expect(plan.leftOut.map(\.reason) == [.notFromPump])

        // Forgotten since, the other pump's days are taken for another source's: too little goes, never too much.
        try file.remove()
        #expect(try await fill(source(new, reaches: -1000)).count([.bolus]) == 0)
        #expect(abs(insulin - Self.doses.reduce(0) { $0 + $1.units }) < 0.001)
    }

    // MARK: The rest

    @Test func glucoseFillsOnlyTheHoles() async throws {
        let readings = (0..<20).map { i in
            PumpRecords.Glucose(date: minutes(Double(i) * 5), mgdl: 100 + i, record: record(6000 + UInt32(i)))
        }
        // Another app's, a minute off, for all but four.
        let held = (0..<16).map { ["sgv": 100, "date": NightscoutTime.milliseconds(minutes(Double($0) * 5 + 1))] }
        let body = try JSONSerialization.data(withJSONObject: held)
        try site.state.withLock { try $0.site.take(body, to: .entries) }
        let plan = try await fill(source(more: PumpRecords(glucose: readings)))
        #expect(plan.items.compactMap(\.entry?.mgdl) == [116, 117, 118, 119])
    }

    /// Only faBolus knows whether a glucose from a phone was typed, and only of its own lately.
    @Test func aPhonesGlucoseGoesOnlyWhenItWasTyped() async throws {
        func typed(_ minute: Double, _ sequence: UInt32, _ detail: BolusDetail?) -> PumpRecords {
            PumpRecords(
                boluses: [
                    PumpBolus(
                        date: minutes(minute + 1), units: 1, bolusId: 1, detail: detail, record: record(sequence + 1))
                ],
                markers: [
                    PumpMarker(date: minutes(minute), kind: .phoneGlucose, mgdl: 140, record: record(sequence))
                ])
        }
        let known = BolusDetail(
            bolusId: 1, phoneCalculation: BolusCalculation(glucose: 140, glucoseTyped: true, pump: pumpA))
        #expect(try await fill(source([], more: typed(-60, 4001, nil))).count([.check]) == 0)
        #expect(try await fill(source([], more: typed(-50, 4011, known))).count([.check]) == 1)
    }

    /// One that still runs would never be given its end, and a site change typed by hand is already there.
    @Test func whatIsThereOrNotOverIsLeft() async throws {
        let more = PumpRecords(
            equipmentChanges: [EquipmentChange(date: minutes(-60), kind: .cannulaFilled, record: record(4003))],
            markers: [
                PumpMarker(date: minutes(-300), kind: .exercise, record: record(4000)),
                PumpMarker(date: minutes(-240), kind: .normal, record: record(4001)),
                PumpMarker(date: minutes(590), kind: .sleep, record: record(4010))
            ])
        try put([["eventType": "Site Change", "created_at": NightscoutTime.text(minutes(-70)), "enteredBy": "me"]])
        let plan = try await fill(source(more: more))
        #expect(plan.count([.equipment]) == 0 && plan.count([.mode]) == 1 && plan.count([.target]) == 1)
        #expect(plan.leftOut.isEmpty)
    }

    @Test func whereThePumpsTimesAreLostNothingOlderGoes() async throws {
        let plan = try await fill(source(Self.doses.filter { $0.minute > 0 }, lostTrack: true, reaches: 0))
        #expect(plan.leftOut.first == .init(from: start, to: t0, reason: .notFromPump, missing: []))
    }
}
