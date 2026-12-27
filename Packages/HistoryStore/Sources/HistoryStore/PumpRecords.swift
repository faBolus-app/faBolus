import Foundation
import SwiftData
import faBolusCore

extension GlucoseHistoryStore {
    /// What is held from `sourceID` between `range`'s ends with the pump record it came from, for a copy of the pump's
    /// records kept elsewhere. A record stored more than once comes back once, as it was first stored, so its time
    /// never changes. Throws rather than answer with less than is held.
    public func pumpRecords(in range: ClosedRange<Date>, sourceID: String) throws -> PumpRecords {
        try Self.pumpRecords(in: range, sourceID: sourceID, context: context)
    }

    /// The same, read off the main actor: a week of records takes long enough to hold up a scroll.
    public nonisolated func pumpRecordsInBackground(
        in range: ClosedRange<Date>, sourceID: String
    ) async throws -> PumpRecords {
        try Self.pumpRecords(in: range, sourceID: sourceID, context: ModelContext(container))
    }

    /// What is held about each bolus from `sourceID`, however old, read off the main actor.
    public nonisolated func bolusDetailsInBackground(sourceID: String) async throws -> [BolusDetail] {
        try ModelContext(container).fetch(
            FetchDescriptor<StoredBolusDetail>(predicate: #Predicate { $0.sourceID == sourceID })
        ).map(\.detail)
    }

    /// The number of the record of `pump` written last, of those anything held came from; `nil` when nothing did. The last
    /// by the pump's clock: rows from before its log started over have higher numbers.
    public func newestSequence(of pump: UInt32, sourceID: String) throws -> UInt32? {
        let serial = Int(pump)
        func newest<Row: PersistentModel & PumpRecordRow>(
            _ held: Predicate<Row>, _ order: [SortDescriptor<Row>]
        ) throws -> PumpRecordID? {
            var newest = FetchDescriptor(predicate: held, sortBy: order)
            newest.fetchLimit = 1
            return try context.fetch(newest).first?.pumpRecord
        }
        let all = [
            try newest(
                #Predicate<StoredGlucose> { $0.sourceID == sourceID && $0.pumpSerial == serial },
                [SortDescriptor(\.pumpTime, order: .reverse), SortDescriptor(\.sequence, order: .reverse)]),
            try newest(
                #Predicate<StoredBolus> { $0.sourceID == sourceID && $0.pumpSerial == serial },
                [SortDescriptor(\.pumpTime, order: .reverse), SortDescriptor(\.sequence, order: .reverse)]),
            try newest(
                #Predicate<StoredDeliveryChange> { $0.sourceID == sourceID && $0.pumpSerial == serial },
                [SortDescriptor(\.pumpTime, order: .reverse), SortDescriptor(\.sequence, order: .reverse)]),
            try newest(
                #Predicate<StoredPumpNotice> { $0.sourceID == sourceID && $0.pumpSerial == serial },
                [SortDescriptor(\.pumpTime, order: .reverse), SortDescriptor(\.sequence, order: .reverse)])
        ]
        return all.compactMap { $0 }.max { ($0.pumpTime, $0.sequence) < ($1.pumpTime, $1.sequence) }?.sequence
    }

    /// The readings held between `range`'s ends from any source but `sourceID`, oldest first, read off the main actor.
    public nonisolated func glucoseInBackground(
        in range: ClosedRange<Date>, notFrom sourceID: String
    ) async throws -> [GlucoseReading] {
        let lo = range.lowerBound, hi = range.upperBound
        return try ModelContext(container).fetch(
            FetchDescriptor<StoredGlucose>(
                predicate: #Predicate { $0.sourceID != sourceID && $0.date >= lo && $0.date <= hi },
                sortBy: [SortDescriptor(\.date)])
        ).map { GlucoseReading(date: $0.date, mgdl: $0.mgdl) }
    }

    private nonisolated static func pumpRecords(
        in range: ClosedRange<Date>, sourceID: String, context: ModelContext
    ) throws -> PumpRecords {
        let lo = range.lowerBound, hi = range.upperBound
        let glucose = try context.fetch(
            FetchDescriptor<StoredGlucose>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi },
                sortBy: [SortDescriptor(\.recordedAt)]))
        let boluses = try context.fetch(
            FetchDescriptor<StoredBolus>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi },
                sortBy: [SortDescriptor(\.recordedAt)]))
        let details = Dictionary(
            try context.fetch(FetchDescriptor<StoredBolusDetail>(predicate: #Predicate { $0.sourceID == sourceID }))
                .map { ($0.bolusId, $0.detail) }, uniquingKeysWith: { $0.merging($1) })
        let carbs = try context.fetch(
            FetchDescriptor<StoredCarb>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi },
                sortBy: [SortDescriptor(\.recordedAt)]))
        let equipment = try context.fetch(
            FetchDescriptor<StoredEquipmentChange>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi },
                sortBy: [SortDescriptor(\.recordedAt)]))
        let markers = try context.fetch(
            FetchDescriptor<StoredPumpMarker>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi },
                sortBy: [SortDescriptor(\.recordedAt)]))
        let notices = try context.fetch(
            FetchDescriptor<StoredPumpNotice>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi },
                sortBy: [SortDescriptor(\.recordedAt)]))
        let changes = try context.fetch(
            FetchDescriptor<StoredDeliveryChange>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi },
                sortBy: [SortDescriptor(\.recordedAt)]))
        let carried = try newestChanges(before: lo, sourceID: sourceID, context: context)

        return PumpRecords(
            glucose: once(glucose) { row in
                row.pumpRecord.map { .init(date: row.date, mgdl: row.mgdl, record: $0) }
            },
            boluses: once(boluses) { row in
                row.pumpRecord.map {
                    PumpBolus(
                        date: row.date, units: row.units, bolusId: row.bolusId,
                        detail: row.bolusId.flatMap { details[$0] }, requestedUnits: row.requestedUnits, record: $0)
                }
            },
            carbs: once(carbs) { row in
                row.pumpRecord.map { CarbMarker(date: row.date, grams: row.grams, record: $0) }
            },
            deliveryChanges: (once(carried + changes) { change($0) }
                + (carried + changes).filter { $0.pumpRecord == nil }.compactMap(change))
                .sorted { ($0.date, $0.record?.sequence ?? 0) < ($1.date, $1.record?.sequence ?? 0) },
            equipmentChanges: once(equipment) { row in
                guard let record = row.pumpRecord, let kind = EquipmentChange.Kind(rawValue: row.kind) else {
                    return nil
                }
                return EquipmentChange(date: row.date, kind: kind, units: row.units, record: record)
            },
            markers: once(markers) { row in
                guard let record = row.pumpRecord, let kind = PumpMarker.Kind(rawValue: row.kind) else { return nil }
                return PumpMarker(
                    date: row.date, kind: kind, mgdl: row.mgdl, movedBySeconds: row.movedBySeconds,
                    control: row.control.flatMap(PumpMarker.Control.init),
                    previousControl: row.previousControl.flatMap(PumpMarker.Control.init), bySchedule: row.bySchedule,
                    plannedMinutes: row.plannedMinutes, record: record)
            },
            notices: once(notices) { row in
                guard let record = row.pumpRecord, let kind = PumpNotice.Kind(rawValue: row.kind) else { return nil }
                let step: PumpNotice.Step =
                    row.raised
                    ? .raised : row.acknowledged == true ? .acknowledged : row.snoozed == true ? .snoozed : .cleared
                return PumpNotice(
                    date: row.date, kind: kind, number: row.number, name: row.name, step: step, record: record)
            })
    }

    /// `rows`, first stored first, as values: the first of each record, oldest first and in the pump's order within
    /// a second.
    private nonisolated static func once<Row: PumpRecordRow, Value>(_ rows: [Row], _ value: (Row) -> Value?) -> [Value]
    {
        var seen: Set<PumpRecordID> = []
        return rows.compactMap { row -> (date: Date, sequence: UInt32, value: Value)? in
            guard let record = row.pumpRecord, seen.insert(record).inserted, let value = value(row) else { return nil }
            return (row.date, record.sequence, value)
        }
        .sorted { ($0.date, $0.sequence) < ($1.date, $1.sequence) }
        .map(\.value)
    }
}

/// A stored row that may name the pump record it came from.
protocol PumpRecordRow {
    var date: Date { get }
    var pumpRecord: PumpRecordID? { get }
}

extension StoredGlucose: PumpRecordRow {
    var pumpRecord: PumpRecordID? { PumpRecordID(serial: pumpSerial, sequence: sequence, pumpTime: pumpTime) }
}
extension StoredBolus: PumpRecordRow {
    var pumpRecord: PumpRecordID? { PumpRecordID(serial: pumpSerial, sequence: sequence, pumpTime: pumpTime) }
}
extension StoredCarb: PumpRecordRow {
    var pumpRecord: PumpRecordID? { PumpRecordID(serial: pumpSerial, sequence: sequence, pumpTime: pumpTime) }
}
extension StoredDeliveryChange: PumpRecordRow {
    var pumpRecord: PumpRecordID? { PumpRecordID(serial: pumpSerial, sequence: sequence, pumpTime: pumpTime) }
}
extension StoredPumpMarker: PumpRecordRow {
    var pumpRecord: PumpRecordID? { PumpRecordID(serial: pumpSerial, sequence: sequence, pumpTime: pumpTime) }
}
extension StoredPumpNotice: PumpRecordRow {
    var pumpRecord: PumpRecordID? { PumpRecordID(serial: pumpSerial, sequence: sequence, pumpTime: pumpTime) }
}
extension StoredEquipmentChange: PumpRecordRow {
    var pumpRecord: PumpRecordID? { PumpRecordID(serial: pumpSerial, sequence: sequence, pumpTime: pumpTime) }
}
