import Foundation
import SwiftData
import Testing
import faBolusCore

@testable import HistoryStore

/// Each value comes back with the pump record it came from, once however often the record was stored.
@MainActor
@Suite struct PumpRecordsTests {
    /// Why it stopped, how a mode began, and a reminder put off all come back, also when a record kept without its
    /// reason is read again.
    @Test func reasonsModesAndRemindersComeBack() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        func ingest(_ reason: StopReason?) throws {
            try store.ingestPumpHistory(
                glucose: [],
                boluses: [BolusMarker(date: t0, units: 1, bolusId: 7, requestedUnits: 2, record: id(1))], carbs: [],
                deliveryChanges: [
                    DeliveryChange(date: t0, kind: .suspended, stopReason: reason, record: id(2))
                ],
                markers: [
                    PumpMarker(date: t0, kind: .sleep, bySchedule: true, record: id(3)),
                    PumpMarker(date: t0, kind: .exercise, plannedMinutes: 45, record: id(4)),
                    PumpMarker(date: t0, kind: .chargingStarted, record: id(5))
                ],
                notices: [
                    PumpNotice(date: t0, kind: .reminder, number: 2, name: "Site", step: .snoozed, record: id(6))
                ], bolusDetails: [BolusDetail(bolusId: 7, extended: false, stopReason: reason)], sourceID: "pump",
                glucosePriority: 1, recordedAt: t0)
        }
        try ingest(nil)
        #expect(try store.pumpRecords(in: all, sourceID: "pump").deliveryChanges.map(\.stopReason) == [nil])
        try ingest(.alarm)
        let held = try store.pumpRecords(in: all, sourceID: "pump")
        #expect(held.deliveryChanges.map(\.stopReason) == [.alarm])
        #expect(held.boluses.map(\.detail?.stopReason) == [.alarm])
        #expect(held.markers.map(\.bySchedule) == [true, nil, nil])
        #expect(held.markers.map(\.plannedMinutes) == [nil, 45, nil])
        #expect(held.markers.map(\.kind) == [.sleep, .exercise, .chargingStarted])
        #expect(held.notices.map(\.step) == [.snoozed] && held.notices.map(\.kind) == [.reminder])
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var all: ClosedRange<Date> { t0.addingTimeInterval(-86_400)...t0.addingTimeInterval(86_400) }

    private func id(_ sequence: UInt32, pump: UInt32 = 1) -> PumpRecordID {
        PumpRecordID(pump: pump, sequence: sequence, pumpTime: 4_000_000_000 + sequence)
    }

    private let had = BolusCalculation(glucose: 150, carbRatio: 9, overridden: false)

    private func ingest(_ store: GlucoseHistoryStore, moved: TimeInterval = 0, pump: UInt32 = 1, at recorded: Date)
        throws
    {
        let at = t0.addingTimeInterval(moved)
        try store.ingestPumpHistory(
            glucose: [GlucoseReading(date: at, mgdl: 120, record: id(1, pump: pump))],
            boluses: [BolusMarker(date: at, units: 1.5, bolusId: 7, requestedUnits: 2, record: id(2, pump: pump))],
            carbs: [CarbMarker(date: at, grams: 30, record: id(3, pump: pump))],
            deliveryChanges: [
                DeliveryChange(
                    date: at, kind: .basalRate, unitsPerHour: 0.8, source: .controlIQ, record: id(4, pump: pump))
            ],
            equipmentChanges: [EquipmentChange(date: at, kind: .cannulaFilled, units: 0.3, record: id(5, pump: pump))],
            markers: [
                PumpMarker(date: at, kind: .fingerstick, mgdl: 95, record: id(6, pump: pump)),
                PumpMarker(date: at, kind: .clockSet, movedBySeconds: -60, record: id(7, pump: pump)),
                PumpMarker(
                    date: at, kind: .controlChange, control: .closedLoop, previousControl: PumpMarker.Control.none,
                    record: id(10, pump: pump))
            ],
            notices: [
                PumpNotice(
                    date: at, kind: .alarm, number: 2, name: "Occlusion", step: .raised, record: id(8, pump: pump)),
                PumpNotice(
                    date: at, kind: .cgmAlert, number: 2, name: "High glucose", step: .acknowledged,
                    record: id(9, pump: pump))
            ], bolusDetails: [BolusDetail(bolusId: 7, automatic: true, calculation: had)], sourceID: "pump",
            glucosePriority: 50,
            recordedAt: recorded)
    }

    @Test func everyValueComesBackWithItsRecord() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try ingest(store, at: t0)
        let records = try store.pumpRecords(in: all, sourceID: "pump")
        #expect(records.glucose == [.init(date: t0, mgdl: 120, record: id(1))])
        #expect(
            records.boluses == [
                PumpBolus(
                    date: t0, units: 1.5, bolusId: 7,
                    detail: BolusDetail(bolusId: 7, automatic: true, calculation: had),
                    requestedUnits: 2,
                    record: id(2))
            ])
        #expect(records.carbs == [CarbMarker(date: t0, grams: 30, record: id(3))])
        #expect(records.deliveryChanges.map(\.record) == [id(4)])
        #expect(records.deliveryChanges.map(\.source) == [.controlIQ])
        #expect(
            records.equipmentChanges == [EquipmentChange(date: t0, kind: .cannulaFilled, units: 0.3, record: id(5))])
        #expect(
            records.markers == [
                PumpMarker(date: t0, kind: .fingerstick, mgdl: 95, record: id(6)),
                PumpMarker(date: t0, kind: .clockSet, movedBySeconds: -60, record: id(7)),
                PumpMarker(
                    date: t0, kind: .controlChange, control: .closedLoop, previousControl: PumpMarker.Control.none,
                    record: id(10))
            ])
        #expect(
            records.notices == [
                PumpNotice(date: t0, kind: .alarm, number: 2, name: "Occlusion", step: .raised, record: id(8)),
                PumpNotice(
                    date: t0, kind: .cgmAlert, number: 2, name: "High glucose", step: .acknowledged, record: id(9))
            ])
    }

    /// A row from before who set the rate was kept gets it when its record is read again, and the same rate set by
    /// another in the same second is a change of its own.
    @Test func aRateReadAgainGetsWhoSetIt() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        for (source, sequence) in [(nil, 4), (.profile, 4), (.controlIQ, 5)] as [(DeliveryChange.Source?, UInt32)] {
            let change = DeliveryChange(
                date: t0, kind: .basalRate, unitsPerHour: 0.8, source: source, record: id(sequence))
            try store.ingestPumpHistory(
                glucose: [], boluses: [], carbs: [], deliveryChanges: [change], sourceID: "pump", glucosePriority: 50)
        }
        #expect(
            try store.pumpRecords(in: all, sourceID: "pump").deliveryChanges.map(\.source) == [.profile, .controlIQ])
    }

    /// The clock anchor can place a record read again a few seconds off, past what the store takes for the same bolus.
    @Test func aRecordStoredTwiceComesBackOnceAtItsFirstTime() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try ingest(store, at: t0)
        try ingest(store, moved: -5, at: t0.addingTimeInterval(60))
        let records = try store.pumpRecords(in: all, sourceID: "pump")
        #expect(records.glucose.map(\.date) == [t0] && records.boluses.map(\.date) == [t0])
        #expect(records.carbs.map(\.date) == [t0] && records.deliveryChanges.map(\.date) == [t0])
        #expect(records.equipmentChanges.map(\.date) == [t0] && records.markers.map(\.date) == [t0, t0, t0])
        #expect(records.notices.map(\.date) == [t0, t0])
    }

    @Test func markersGoWithTheHistory() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try ingest(store, at: t0)
        store.deleteGlucose(olderThan: t0.addingTimeInterval(-1))
        #expect(try store.pumpRecords(in: all, sourceID: "pump").markers.count == 3)
        store.deleteGlucose(olderThan: t0.addingTimeInterval(1))
        #expect(try store.pumpRecords(in: all, sourceID: "pump").markers.isEmpty)
        try ingest(store, at: t0)
        store.clear()
        #expect(try store.pumpRecords(in: all, sourceID: "pump").markers.isEmpty)
    }

    @Test func otherSourcesGlucoseIsReadApartFromThePumps() async throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try ingest(store, at: t0)
        store.ingestGlucose(
            [GlucoseReading(date: t0.addingTimeInterval(9), mgdl: 88)], sourceID: "dexcom-share", priority: 10)
        let other = try await store.glucoseInBackground(in: all, notFrom: "pump")
        #expect(other.map(\.mgdl) == [88] && other.map(\.date) == [t0.addingTimeInterval(9)])
    }

    @Test func twoPumpsWithTheSameNumbersAreKeptApart() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try ingest(store, at: t0)
        try ingest(store, moved: 3600, pump: 2, at: t0.addingTimeInterval(3600))
        #expect(try store.pumpRecords(in: all, sourceID: "pump").boluses.map(\.record?.pump) == [1, 2])
    }

    @Test func aValueWithNoRecordOrAnotherSourceIsLeftOutButADeliveryChangeStays() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try store.ingestPumpHistory(
            glucose: [GlucoseReading(date: t0, mgdl: 120)], boluses: [BolusMarker(date: t0, units: 1)],
            carbs: [CarbMarker(date: t0, grams: 5)],
            deliveryChanges: [DeliveryChange(date: t0, kind: .basalRate, unitsPerHour: 1)], sourceID: "pump",
            glucosePriority: 50)
        store.ingestGlucose([GlucoseReading(date: t0, mgdl: 90)], sourceID: "dexcom", priority: 80)
        let records = try store.pumpRecords(in: all, sourceID: "pump")
        #expect(records.glucose.isEmpty && records.boluses.isEmpty && records.carbs.isEmpty)
        #expect(records.deliveryChanges.count == 1 && records.deliveryChanges.first?.record == nil)
    }

    @Test func theRateInEffectAtTheStartComesFirst() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try ingest(store, at: t0)
        let later = t0.addingTimeInterval(600)...t0.addingTimeInterval(1200)
        #expect(try store.pumpRecords(in: later, sourceID: "pump").deliveryChanges.map(\.record) == [id(4)])
    }

    @Test func fillsAndSensorStartsArePrunedAndClearedWithTheRest() throws {
        let store = try GlucoseHistoryStore(inMemory: true)
        try ingest(store, at: t0)
        store.deleteGlucose(olderThan: t0.addingTimeInterval(-60))
        #expect(try store.pumpRecords(in: all, sourceID: "pump").equipmentChanges.count == 1)
        store.deleteGlucose(olderThan: t0.addingTimeInterval(60))
        #expect(try store.pumpRecords(in: all, sourceID: "pump").equipmentChanges.isEmpty)
        try ingest(store, at: t0)
        store.clear()
        #expect(try store.pumpRecords(in: all, sourceID: "pump") == PumpRecords())
    }
}
