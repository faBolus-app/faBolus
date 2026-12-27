import XCTest
import faBolusCore
@testable import HistoryStore

@MainActor
final class HistoryStoreTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeStore() throws -> GlucoseHistoryStore { try GlucoseHistoryStore(inMemory: true) }

    func testPersistAndQueryGlucose() throws {
        let store = try makeStore()
        store.ingestGlucose(
            [
                GlucoseReading(date: t0, mgdl: 120),
                GlucoseReading(date: t0.addingTimeInterval(300), mgdl: 130)
            ],
            sourceID: "dexcomG7", priority: 100)
        let out = store.glucose(in: t0.addingTimeInterval(-60)...t0.addingTimeInterval(600))
        XCTAssertEqual(out.map(\.mgdl), [120, 130])
    }

    /// Rows from before the pump's log started over have higher numbers, and were written before.
    func testNewestRecordIsTheLastThePumpWrote() throws {
        let store = try makeStore()
        XCTAssertNil(try store.newestSequence(of: 1, sourceID: "pump"))
        func reading(_ sequence: UInt32, _ pumpTime: UInt32, _ pump: UInt32 = 1) -> GlucoseReading {
            GlucoseReading(
                date: t0, mgdl: 100, record: PumpRecordID(pump: pump, sequence: sequence, pumpTime: pumpTime))
        }
        try store.ingestPumpHistory(
            glucose: [reading(22_000, 100), reading(40, 900), reading(39, 900), reading(77, 5000, 2)], boluses: [],
            carbs: [], sourceID: "pump", glucosePriority: 50)
        XCTAssertEqual(try store.newestSequence(of: 1, sourceID: "pump"), 40)
        XCTAssertNil(try store.newestSequence(of: 3, sourceID: "pump"))
    }

    func testHigherPrioritySourceWinsSameSlot() throws {
        let store = try makeStore()
        // Same 5-min slot from two sources: the higher-priority (local BLE) must win over the cloud follow.
        store.ingestGlucose([GlucoseReading(date: t0, mgdl: 100)], sourceID: "nightscout", priority: 30)
        store.ingestGlucose(
            [GlucoseReading(date: t0.addingTimeInterval(60), mgdl: 142)], sourceID: "dexcomG7", priority: 100)
        let out = store.glucose(in: t0.addingTimeInterval(-300)...t0.addingTimeInterval(300))
        XCTAssertEqual(out.count, 1, "one reading per 5-min slot")
        XCTAssertEqual(out[0].mgdl, 142, "higher-priority source wins")
    }

    func testRecencyBreaksTieSamePriority() throws {
        let store = try makeStore()
        store.ingestGlucose(
            [GlucoseReading(date: t0, mgdl: 100)], sourceID: "nightscout", priority: 30,
            recordedAt: t0)
        store.ingestGlucose(
            [GlucoseReading(date: t0.addingTimeInterval(60), mgdl: 110)], sourceID: "nightscout",
            priority: 30, recordedAt: t0.addingTimeInterval(3600))
        let out = store.glucose(in: t0.addingTimeInterval(-300)...t0.addingTimeInterval(300))
        XCTAssertEqual(out[0].mgdl, 110, "later recordedAt wins the tie")
    }

    /// The logbook's events are kept once per sequence number, read newest first, and survive reopening
    /// the store; clearing one source leaves the others.
    func testHistoryEventsPersistOncePerSequenceAndClearBySource() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.store")
        let older = HistoryEvent(id: 7, date: t0, category: .autoCorrection, title: "Control-IQ auto-corrected")
        let newer = HistoryEvent(
            id: 8, date: t0.addingTimeInterval(60), category: .bolus, title: "Bolus", detail: "1 U")
        do {
            let store = try GlucoseHistoryStore(url: url)
            try store.ingestPumpHistory(
                glucose: [], boluses: [], carbs: [], events: [older, newer], sourceID: "pump", glucosePriority: 50)
            try store.ingestPumpHistory(
                glucose: [], boluses: [], carbs: [], events: [newer], sourceID: "pump", glucosePriority: 50)
            try store.ingestPumpHistory(
                glucose: [], boluses: [], carbs: [], events: [older], sourceID: "other", glucosePriority: 50)
        }
        let reopened = try GlucoseHistoryStore(url: url)
        XCTAssertEqual(try reopened.historyEvents(sourceID: "pump", limit: 10), [newer, older])
        XCTAssertEqual(try reopened.historyEvents(sourceID: "pump", limit: 1), [newer])
        try reopened.clearHistoryEvents(sourceID: "pump")
        XCTAssertEqual(try reopened.historyEvents(sourceID: "pump", limit: 10), [])
        XCTAssertEqual(try reopened.historyEvents(sourceID: "other", limit: 10), [older])
    }

    /// The completed boluses from pump history are kept once per sequence number, survive reopening the
    /// store, and go with their source's clear: another log's bolus IDs say nothing about this one's.
    func testBolusRecordsPersistOncePerSequenceAndClearBySource() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.store")
        let older = PumpBolusRecord(sequence: 7, bolusId: 500, pumpTime: 1_000, deliveredUnits: 1, requestedUnits: 1)
        let newer = PumpBolusRecord(sequence: 9, bolusId: 501, pumpTime: 2_000, deliveredUnits: 0.5, requestedUnits: 2)
        do {
            let store = try GlucoseHistoryStore(url: url)
            try store.ingestPumpHistory(
                glucose: [], boluses: [], carbs: [], bolusRecords: [older, newer], sourceID: "pump",
                glucosePriority: 50)
            try store.ingestPumpHistory(
                glucose: [], boluses: [], carbs: [], bolusRecords: [newer], sourceID: "pump", glucosePriority: 50)
            try store.ingestPumpHistory(
                glucose: [], boluses: [], carbs: [], bolusRecords: [older], sourceID: "other", glucosePriority: 50)
        }
        let reopened = try GlucoseHistoryStore(url: url)
        XCTAssertEqual(try reopened.bolusRecords(sourceID: "pump"), [newer, older])
        try reopened.clearBolusRecords(sourceID: "pump")
        XCTAssertEqual(try reopened.bolusRecords(sourceID: "pump"), [])
        XCTAssertEqual(try reopened.bolusRecords(sourceID: "other"), [older])
        reopened.clear()
        XCTAssertEqual(try reopened.bolusRecords(sourceID: "other"), [])
    }

    /// Only the newest `bolusRecordLimit` completed boluses are kept.
    func testBolusRecordsAreTrimmedToTheLimit() throws {
        let store = try makeStore()
        let limit = GlucoseHistoryStore.bolusRecordLimit
        let records = (1...(limit + 3)).map {
            PumpBolusRecord(
                sequence: UInt32($0), bolusId: $0, pumpTime: UInt32($0), deliveredUnits: 1, requestedUnits: 1)
        }
        try store.ingestPumpHistory(
            glucose: [], boluses: [], carbs: [], bolusRecords: records, sourceID: "pump", glucosePriority: 50)
        let kept = try store.bolusRecords(sourceID: "pump")
        XCTAssertEqual(kept.count, limit)
        XCTAssertEqual(kept.first?.sequence, UInt32(limit + 3))
        XCTAssertEqual(kept.last?.sequence, 4)
    }

    /// A source keeps only its newest `eventLimit` events; records sharing a time come back later record
    /// first, the order the session keeps in memory.
    func testHistoryEventsAreTrimmedToTheLimitAndTiesGoBySequence() throws {
        let store = try makeStore()
        let events = (1...5).map { i in
            HistoryEvent(
                id: UInt32(i), date: t0.addingTimeInterval(i <= 2 ? 0 : Double(i) * 60), category: .bolus, title: "\(i)"
            )
        }
        try store.ingestPumpHistory(
            glucose: [], boluses: [], carbs: [], events: events, eventLimit: 4, sourceID: "pump", glucosePriority: 50)
        XCTAssertEqual(try store.historyEvents(sourceID: "pump", limit: 10).map(\.id), [5, 4, 3, 2])
        XCTAssertEqual(events.sorted(by: HistoryEvent.newestFirst).map(\.id), [5, 4, 3, 2, 1])
    }

    func testTimeInRange() throws {
        let store = try makeStore()
        // 8 in-range (120) + 2 low (50) over distinct 5-min slots → 80% TIR.
        var readings: [GlucoseReading] = []
        for i in 0..<8 { readings.append(GlucoseReading(date: t0.addingTimeInterval(Double(i) * 300), mgdl: 120)) }
        for i in 8..<10 { readings.append(GlucoseReading(date: t0.addingTimeInterval(Double(i) * 300), mgdl: 50)) }
        store.ingestGlucose(readings, sourceID: "dexcomG7", priority: 100)
        let stats = store.statistics(in: t0.addingTimeInterval(-60)...t0.addingTimeInterval(3000))
        XCTAssertEqual(stats.count, 10)
        XCTAssertEqual(stats.timeInRangePct, 80, accuracy: 0.1)
    }

    func testClearAndRetention() throws {
        let store = try makeStore()
        store.ingestGlucose(
            [GlucoseReading(date: t0.addingTimeInterval(-40 * 86400), mgdl: 100)],  // old
            sourceID: "dexcomG7", priority: 100)
        store.ingestGlucose([GlucoseReading(date: t0, mgdl: 120)], sourceID: "dexcomG7", priority: 100)  // recent
        XCTAssertEqual(store.glucoseCount(), 2)

        store.deleteGlucose(olderThan: t0.addingTimeInterval(-30 * 86400))
        XCTAssertEqual(store.glucoseCount(), 1, "auto-delete drops the >30-day-old reading")

        store.clear()
        XCTAssertEqual(store.glucoseCount(), 0, "clear wipes everything")
    }

    /// Writing the same pump history twice (a retried sync) keeps one bolus and one carb entry.
    func testPumpHistoryWrittenTwiceIsKeptOnce() throws {
        let store = try makeStore()
        let range = t0.addingTimeInterval(-600)...t0.addingTimeInterval(600)
        // The second write's times are a fraction of a second off, as a re-anchored pump clock places them.
        for shift in [0, 0.4] {
            let at = t0.addingTimeInterval(shift)
            try store.ingestPumpHistory(
                glucose: [GlucoseReading(date: at, mgdl: 140)], boluses: [BolusMarker(date: at, units: 2)],
                carbs: [CarbMarker(date: at, grams: 30)], sourceID: "pump", glucosePriority: 50)
        }
        XCTAssertEqual(store.boluses(in: range).map(\.units), [2])
        XCTAssertEqual(store.carbs(in: range).map(\.grams), [30])
        XCTAssertEqual(store.glucose(in: range).count, 1)
    }
}
