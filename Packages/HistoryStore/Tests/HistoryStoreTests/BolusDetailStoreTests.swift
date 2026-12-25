import Foundation
import Testing
import faBolusCore

@testable import HistoryStore

/// Bolus details merge by bolus ID across syncs and come back with their bolus; readings come back with
/// their source.
@MainActor
@Suite struct BolusDetailStoreTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aBolusComesBackWithItsDetailsMergedAcrossSyncs() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        // The request and delivery records arrive in one sync, the completion in the next.
        try store.ingestPumpHistory(
            glucose: [], boluses: [], carbs: [],
            bolusDetails: [
                BolusDetail(bolusId: 7, carbGrams: 40), BolusDetail(bolusId: 7, automatic: false, extended: false)
            ],
            sourceID: "pump", glucosePriority: 50, recordedAt: t0)
        try store.ingestPumpHistory(
            glucose: [], boluses: [BolusMarker(date: t0.addingTimeInterval(120), units: 2.5, bolusId: 7)], carbs: [],
            sourceID: "pump", glucosePriority: 50, recordedAt: t0.addingTimeInterval(120))
        let boluses = store.pumpBoluses(in: t0...t0.addingTimeInterval(600))
        #expect(boluses.count == 1)
        #expect(boluses.first?.detail == BolusDetail(bolusId: 7, automatic: false, carbGrams: 40, extended: false))
    }

    /// The phone's own calculation is filed when the bolus is sent, before the pump's records of it are read.
    @Test func thePhonesCalculationStaysBesideThePumps() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        let used = BolusCalculation(carbRatio: 9), said = BolusCalculation(insulinOnBoard: 0, fromPhone: true)
        for detail in [BolusDetail(bolusId: 7, phoneCalculation: used), BolusDetail(bolusId: 7, calculation: said)] {
            try store.ingestPumpHistory(
                glucose: [], boluses: [], carbs: [], bolusDetails: [detail], sourceID: "pump", glucosePriority: 50)
        }
        try store.ingestPumpHistory(
            glucose: [], boluses: [BolusMarker(date: t0, units: 1, bolusId: 7)], carbs: [], sourceID: "pump",
            glucosePriority: 50)
        #expect(
            store.pumpBoluses(in: t0...t0).first?.detail
                == BolusDetail(bolusId: 7, calculation: said, phoneCalculation: used))
    }

    @Test func aBolusWithoutDetailsComesBackWithNone() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try store.ingestPumpHistory(
            glucose: [], boluses: [BolusMarker(date: t0, units: 1)], carbs: [], sourceID: "pump", glucosePriority: 50)
        #expect(store.pumpBoluses(in: t0...t0).first?.detail == nil)
    }

    /// A detail recorded at the bolus's start survives a cutoff that keeps the bolus completed hours later.
    @Test func pruningKeepsTheDetailOfAKeptBolusAndClearDropsAll() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try store.ingestPumpHistory(
            glucose: [], boluses: [], carbs: [], bolusDetails: [BolusDetail(bolusId: 3, automatic: true)],
            sourceID: "pump", glucosePriority: 50, recordedAt: t0)
        try store.ingestPumpHistory(
            glucose: [], boluses: [BolusMarker(date: t0.addingTimeInterval(7200), units: 1, bolusId: 3)], carbs: [],
            sourceID: "pump", glucosePriority: 50, recordedAt: t0.addingTimeInterval(7200))
        store.deleteGlucose(olderThan: t0.addingTimeInterval(3600))
        #expect(store.pumpBoluses(in: t0...t0.addingTimeInterval(9000)).first?.detail?.automatic == true)
        store.clear()
        #expect(store.pumpBoluses(in: t0...t0.addingTimeInterval(9000)).isEmpty)
    }

    @Test func aDetailLongPastTheCutoffIsPruned() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try store.ingestPumpHistory(
            glucose: [], boluses: [], carbs: [], bolusDetails: [BolusDetail(bolusId: 4, carbGrams: 20)],
            sourceID: "pump", glucosePriority: 50, recordedAt: t0)
        store.deleteGlucose(olderThan: t0.addingTimeInterval(GlucoseHistoryStore.detailRetentionMargin + 60))
        // A bolus with the same ID stored afterwards (a reset pump reusing IDs) gets no stale detail.
        try store.ingestPumpHistory(
            glucose: [], boluses: [BolusMarker(date: t0.addingTimeInterval(86400), units: 1, bolusId: 4)], carbs: [],
            sourceID: "pump", glucosePriority: 50)
        #expect(store.pumpBoluses(in: t0...t0.addingTimeInterval(90000)).first?.detail == nil)
    }

    @Test func readingsComeBackWithTheSourceTheSlotWasChosenFrom() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try store.ingestPumpHistory(
            glucose: [GlucoseReading(date: t0, mgdl: 120)], boluses: [], carbs: [], sourceID: "pump",
            glucosePriority: 50)
        store.ingestGlucose(
            [GlucoseReading(date: t0.addingTimeInterval(30), mgdl: 124)], sourceID: "dexcom", priority: 80)
        let sourced = store.sourcedGlucose(in: t0.addingTimeInterval(-60)...t0.addingTimeInterval(60))
        #expect(sourced == [SourcedGlucoseReading(date: t0.addingTimeInterval(30), mgdl: 124, sourceID: "dexcom")])
        #expect(store.glucose(in: t0.addingTimeInterval(-60)...t0.addingTimeInterval(60)).map(\.mgdl) == [124])
    }
}
