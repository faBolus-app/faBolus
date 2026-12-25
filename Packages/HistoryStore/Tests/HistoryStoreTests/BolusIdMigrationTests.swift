import Foundation
import SwiftData
import Testing
import faBolusCore

@testable import HistoryStore

/// A store saved before boluses kept their pump bolus ID (and before bolus details existed) opens with its
/// boluses intact, each with no ID and no detail. The seed declares a local `StoredBolus` with the old
/// fields, the same class name as the production type, so SwiftData writes the old table.
@Model private final class StoredBolus {
    var date: Date
    var units: Double
    var sourceID: String
    var recordedAt: Date
    init(date: Date, units: Double, sourceID: String, recordedAt: Date) {
        self.date = date
        self.units = units
        self.sourceID = sourceID
        self.recordedAt = recordedAt
    }
}

@MainActor
@Suite struct BolusIdMigrationTests {
    @Test func bolusesSavedBeforeTheIdOpenWithNoIdOrDetail() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.store")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        do {
            let container = try ModelContainer(for: StoredBolus.self, configurations: ModelConfiguration(url: url))
            container.mainContext.insert(StoredBolus(date: t0, units: 1.5, sourceID: "pump", recordedAt: t0))
            try container.mainContext.save()
        }
        let store = try GlucoseHistoryStore(url: url)
        let boluses = store.pumpBoluses(in: t0...t0)
        #expect(boluses.map(\.units) == [1.5])
        #expect(boluses.first?.bolusId == nil && boluses.first?.detail == nil)
        // Nor does it name its pump record; one stored now does.
        let record = PumpRecordID(pump: 1, sequence: 2, pumpTime: 3)
        try store.ingestPumpHistory(
            glucose: [], boluses: [BolusMarker(date: t0.addingTimeInterval(60), units: 2, record: record)], carbs: [],
            sourceID: "pump", glucosePriority: 50)
        let recorded = try store.pumpRecords(in: t0...t0.addingTimeInterval(60), sourceID: "pump").boluses
        #expect(recorded.map(\.record) == [record])
    }
}
