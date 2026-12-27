import Foundation
import SwiftData
import faBolusCore

/// faBolus's persistent history store: the pump's glucose, boluses, carbs, basal changes and logbook, and the backup CGM's
/// readings, read back for the chart and time-in-range. On-device only.
///
/// Merge rule (multi-source): de-duplicate readings in the same 5-min slot, keeping the **higher source
/// priority** (imports / local BLE outrank cloud follows, per `GlucoseSource.priority`), ties broken by
/// the most recent `recordedAt` — the same policy as `GlucoseArbiter`.
///
/// Retention is the app's: it keeps one day of glucose, or seven while records are uploaded
/// (`deleteGlucose(olderThan:)` at launch), and `clear()` wipes everything.
@MainActor
public final class GlucoseHistoryStore {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    public convenience init(inMemory: Bool = false) throws {
        // Never in iCloud. Left to itself, SwiftData syncs the store in any app signed with an iCloud container, which the
        // backups' folder is. This one stays on the phone, and couldn't be opened at all: a synced store needs a default for
        // every value.
        try self.init(
            ModelConfiguration(isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none), onDisk: !inMemory)
    }

    /// A store on disk at `url`.
    public convenience init(url: URL) throws {
        try self.init(ModelConfiguration(url: url, cloudKitDatabase: .none), onDisk: true)
    }

    private init(_ config: ModelConfiguration, onDisk: Bool) throws {
        container = try ModelContainer(
            for: StoredGlucose.self, StoredBolus.self, StoredCarb.self, StoredDeliveryChange.self,
            StoredHistoryEvent.self, StoredBolusRecord.self, StoredBolusDetail.self, StoredEquipmentChange.self,
            StoredPumpMarker.self, StoredPumpNotice.self,
            configurations: config)
        if onDisk { Self.pinFileProtection(storeURL: config.url) }
    }

    /// Pins the on-disk SwiftData store (and its `-wal` / `-shm` siblings) to
    /// `completeUntilFirstUserAuthentication`: encrypted at rest, still readable at a locked background
    /// relaunch when the pump/CGM sync writes new history. Deliberately NOT `.complete` (which would lock
    /// history writes/reads whenever the device locks). New files created later inherit iOS's default
    /// protection class, which is also `CompleteUntilFirstUserAuthentication`; this pins existing files
    /// explicitly. Best-effort: platforms without file protection (the Simulator) silently no-op.
    private static func pinFileProtection(storeURL: URL) {
        let fm = FileManager.default
        let attrs: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        for url in [
            storeURL,
            URL(fileURLWithPath: storeURL.path + "-wal"),
            URL(fileURLWithPath: storeURL.path + "-shm")
        ]
        where fm.fileExists(atPath: url.path) {
            try? fm.setAttributes(attrs, ofItemAtPath: url.path)
        }
    }

    // MARK: Ingest

    public func ingest(_ samples: [GlucoseSample], priority: Int, recordedAt: Date = Date()) {
        for s in samples {
            context.insert(
                StoredGlucose(
                    date: s.date, mgdl: s.mgdl, sourceID: s.sourceID,
                    priority: priority, recordedAt: recordedAt))
        }
        try? context.save()
    }

    public func ingestGlucose(
        _ readings: [GlucoseReading], sourceID: String, priority: Int,
        recordedAt: Date = Date()
    ) {
        for r in readings {
            context.insert(
                StoredGlucose(
                    date: r.date, mgdl: r.mgdl, sourceID: sourceID,
                    priority: priority, recordedAt: recordedAt))
        }
        try? context.save()
    }

    /// Pump history in one save that throws when it fails, so the caller can keep the records and try
    /// again. A bolus, carb entry or delivery change already held from `sourceID` with the same amount within 2 seconds is
    /// skipped, so writing the same records twice (a retried sync, whose times move by the pump clock
    /// anchor's sub-second drift) doesn't count it twice; glucose needs no such check, because a query
    /// keeps one reading per 5-minute slot.
    ///
    /// The logbook's events go in the same save, one per pump sequence number, so the logbook and the
    /// chart never disagree about what the phone holds.
    ///
    /// - Parameter eventLimit: how many of the source's events to keep, newest first; older ones are
    ///   deleted in the same save. All are kept when `nil`.
    /// - Parameter bolusRecords: the completed boluses among the records, one per pump sequence number,
    ///   of which the newest `bolusRecordLimit` are kept.
    public func ingestPumpHistory(
        glucose: [GlucoseReading], boluses: [BolusMarker], carbs: [CarbMarker],
        deliveryChanges: [DeliveryChange] = [], equipmentChanges: [EquipmentChange] = [],
        markers: [PumpMarker] = [], notices: [PumpNotice] = [], events: [HistoryEvent] = [], eventLimit: Int? = nil,
        bolusRecords: [PumpBolusRecord] = [], bolusDetails: [BolusDetail] = [], sourceID: String,
        glucosePriority: Int, recordedAt: Date = Date()
    ) throws {
        let slack: TimeInterval = 2
        let dates = boluses.map(\.date) + carbs.map(\.date) + deliveryChanges.map(\.date)
        let lo = (dates.min() ?? .distantFuture).addingTimeInterval(-slack)
        let hi = (dates.max() ?? .distantPast).addingTimeInterval(slack)
        let heldBoluses = try context.fetch(
            FetchDescriptor<StoredBolus>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi })
        ).map { (date: $0.date, amount: $0.units) }
        let heldCarbs = try context.fetch(
            FetchDescriptor<StoredCarb>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi })
        ).map { (date: $0.date, amount: $0.grams) }
        let heldChanges = try context.fetch(
            FetchDescriptor<StoredDeliveryChange>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.date >= lo && $0.date <= hi })
        )
        func isHeld(_ held: [(date: Date, amount: Double)], _ date: Date, _ amount: Double) -> Bool {
            held.contains { abs($0.date.timeIntervalSince(date)) <= slack && abs($0.amount - amount) < 0.0005 }
        }
        for r in glucose {
            context.insert(
                StoredGlucose(
                    date: r.date, mgdl: r.mgdl, sourceID: sourceID, priority: glucosePriority, recordedAt: recordedAt,
                    record: r.record))
        }
        for b in boluses where !isHeld(heldBoluses, b.date, b.units) {
            context.insert(
                StoredBolus(
                    date: b.date, units: b.units, sourceID: sourceID, recordedAt: recordedAt, bolusId: b.bolusId,
                    requestedUnits: b.requestedUnits, record: b.record))
        }
        for detail in bolusDetails { mergeDetail(detail, sourceID: sourceID, recordedAt: recordedAt) }
        for c in carbs where !isHeld(heldCarbs, c.date, c.grams) {
            context.insert(
                StoredCarb(
                    date: c.date, grams: c.grams, sourceID: sourceID, recordedAt: recordedAt, record: c.record))
        }
        for d in deliveryChanges {
            let held = heldChanges.first {
                $0.kind == d.kind.rawValue && abs($0.date.timeIntervalSince(d.date)) <= slack
                    && abs($0.unitsPerHour - d.unitsPerHour) < 0.0005
                    && ($0.source == nil || d.source == nil || $0.source == d.source?.rawValue)
            }
            if let held {
                // The record beside it, or a second read of a row kept before this was, says who set the rate, or
                // why it stopped.
                if held.source == nil, let source = d.source { held.source = source.rawValue }
                if held.stopReason == nil, let reason = d.stopReason { held.stopReason = reason.rawValue }
                continue
            }
            context.insert(
                StoredDeliveryChange(
                    date: d.date, kind: d.kind.rawValue, unitsPerHour: d.unitsPerHour, source: d.source?.rawValue,
                    stopReason: d.stopReason?.rawValue, sourceID: sourceID, recordedAt: recordedAt, record: d.record))
        }
        // One read twice is stored twice and told apart by its record when read back (`pumpRecords`).
        for change in equipmentChanges {
            context.insert(StoredEquipmentChange(change, sourceID: sourceID, recordedAt: recordedAt))
        }
        for marker in markers {
            context.insert(StoredPumpMarker(marker, sourceID: sourceID, recordedAt: recordedAt))
        }
        for notice in notices {
            context.insert(StoredPumpNotice(notice, sourceID: sourceID, recordedAt: recordedAt))
        }
        if !events.isEmpty {
            let sequences = events.map { Int($0.id) }
            let heldEvents = Set(
                try context.fetch(
                    FetchDescriptor<StoredHistoryEvent>(
                        predicate: #Predicate { $0.sourceID == sourceID && sequences.contains($0.sequence) })
                ).map(\.sequence))
            for e in events where !heldEvents.contains(Int(e.id)) {
                context.insert(
                    StoredHistoryEvent(
                        sequence: Int(e.id), date: e.date, category: e.category.rawValue, title: e.title,
                        detail: e.detail, sourceID: sourceID))
            }
            // Sorted in memory: a fetch offset doesn't skip the events inserted above, which aren't saved yet.
            if let eventLimit {
                for e in try context.fetch(Self.newestEvents(sourceID: sourceID)).dropFirst(eventLimit) {
                    context.delete(e)
                }
            }
        }
        if !bolusRecords.isEmpty {
            let sequences = bolusRecords.map { Int($0.sequence) }
            let held = Set(
                try context.fetch(
                    FetchDescriptor<StoredBolusRecord>(
                        predicate: #Predicate { $0.sourceID == sourceID && sequences.contains($0.sequence) })
                ).map(\.sequence))
            for r in bolusRecords where !held.contains(Int(r.sequence)) {
                context.insert(
                    StoredBolusRecord(
                        sequence: Int(r.sequence), bolusId: r.bolusId, pumpTime: Int(r.pumpTime),
                        deliveredUnits: r.deliveredUnits, requestedUnits: r.requestedUnits, sourceID: sourceID))
            }
            for r in try context.fetch(Self.newestBolusRecords(sourceID: sourceID)).dropFirst(Self.bolusRecordLimit) {
                context.delete(r)
            }
        }
        try context.save()
    }

    /// How many completed-bolus records are kept per source: an unknown bolus outcome is settled from one
    /// only while it's recent, so a few days of boluses is plenty.
    public static let bolusRecordLimit = 200

    /// The completed boluses held from `sourceID`, newest first.
    public func bolusRecords(sourceID: String) throws -> [PumpBolusRecord] {
        try context.fetch(Self.newestBolusRecords(sourceID: sourceID)).map {
            PumpBolusRecord(
                sequence: UInt32(clamping: $0.sequence), bolusId: $0.bolusId, pumpTime: UInt32(clamping: $0.pumpTime),
                deliveredUnits: $0.deliveredUnits, requestedUnits: $0.requestedUnits)
        }
    }

    /// Removes the completed-bolus records from `sourceID`, as when the pump they came from is forgotten or
    /// its log restarts: another log's bolus IDs say nothing about this one's.
    public func clearBolusRecords(sourceID: String) throws {
        try context.delete(model: StoredBolusRecord.self, where: #Predicate { $0.sourceID == sourceID })
        try context.save()
    }

    private static func newestBolusRecords(sourceID: String) -> FetchDescriptor<StoredBolusRecord> {
        FetchDescriptor(
            predicate: #Predicate { $0.sourceID == sourceID }, sortBy: [SortDescriptor(\.sequence, order: .reverse)])
    }

    /// The logbook's events from `sourceID`, in `HistoryEvent.newestFirst` order.
    public func historyEvents(sourceID: String, limit: Int) throws -> [HistoryEvent] {
        var desc = Self.newestEvents(sourceID: sourceID)
        desc.fetchLimit = limit
        return try context.fetch(desc).map {
            HistoryEvent(
                id: UInt32(clamping: $0.sequence), date: $0.date,
                category: HistoryEvent.Category(rawValue: $0.category) ?? .other, title: $0.title,
                detail: $0.detail)
        }
    }

    private static func newestEvents(sourceID: String) -> FetchDescriptor<StoredHistoryEvent> {
        FetchDescriptor(
            predicate: #Predicate { $0.sourceID == sourceID },
            sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.sequence, order: .reverse)])
    }

    /// Removes the logbook's events from `sourceID`, as when the pump they came from is forgotten.
    public func clearHistoryEvents(sourceID: String) throws {
        try context.delete(model: StoredHistoryEvent.self, where: #Predicate { $0.sourceID == sourceID })
        try context.save()
    }

    // MARK: Query (conflict-resolved)

    /// Glucose in range, de-duplicated to one reading per 5-min slot (priority, then recency).
    public func glucose(in range: ClosedRange<Date>) -> [GlucoseReading] {
        sourcedGlucose(in: range).map { GlucoseReading(date: $0.date, mgdl: $0.mgdl) }
    }

    /// `glucose(in:)` with the source each slot's reading came from, for a model that compares only
    /// readings from the same source (a change between two sensors isn't glucose moving). Dated by
    /// measurement time.
    public func sourcedGlucose(in range: ClosedRange<Date>) -> [SourcedGlucoseReading] {
        let lo = range.lowerBound, hi = range.upperBound
        var desc = FetchDescriptor<StoredGlucose>(predicate: #Predicate { $0.date >= lo && $0.date <= hi })
        desc.sortBy = [SortDescriptor(\.date)]
        let rows = (try? context.fetch(desc)) ?? []
        var best: [Int: StoredGlucose] = [:]
        for r in rows {
            let slot = Int(r.date.timeIntervalSince1970 / 300)
            if let cur = best[slot] {
                if r.priority > cur.priority || (r.priority == cur.priority && r.recordedAt >= cur.recordedAt) {
                    best[slot] = r
                }
            } else {
                best[slot] = r
            }
        }
        return best.values.sorted { $0.date < $1.date }.map {
            SourcedGlucoseReading(date: $0.date, mgdl: $0.mgdl, sourceID: $0.sourceID)
        }
    }

    public func boluses(in range: ClosedRange<Date>) -> [BolusMarker] {
        let lo = range.lowerBound, hi = range.upperBound
        var desc = FetchDescriptor<StoredBolus>(predicate: #Predicate { $0.date >= lo && $0.date <= hi })
        desc.sortBy = [SortDescriptor(\.date)]
        return ((try? context.fetch(desc)) ?? []).map { BolusMarker(date: $0.date, units: $0.units) }
    }

    /// The completed boluses in `range`, oldest first, each with its detail when one was recorded.
    public func pumpBoluses(in range: ClosedRange<Date>) -> [PumpBolus] {
        let lo = range.lowerBound, hi = range.upperBound
        var desc = FetchDescriptor<StoredBolus>(predicate: #Predicate { $0.date >= lo && $0.date <= hi })
        desc.sortBy = [SortDescriptor(\.date)]
        let boluses = (try? context.fetch(desc)) ?? []
        let ids = Array(Set(boluses.compactMap(\.bolusId)))
        var details: [String: BolusDetail] = [:]
        if !ids.isEmpty {
            let wanted = FetchDescriptor<StoredBolusDetail>(predicate: #Predicate { ids.contains($0.bolusId) })
            for row in (try? context.fetch(wanted)) ?? [] {
                details["\(row.sourceID)/\(row.bolusId)"] = row.detail
            }
        }
        return boluses.map { b in
            PumpBolus(
                date: b.date, units: b.units, bolusId: b.bolusId,
                detail: b.bolusId.flatMap { details["\(b.sourceID)/\($0)"] }, requestedUnits: b.requestedUnits,
                record: PumpRecordID(serial: b.pumpSerial, sequence: b.sequence, pumpTime: b.pumpTime))
        }
    }

    private func mergeDetail(_ detail: BolusDetail, sourceID: String, recordedAt: Date) {
        let id = detail.bolusId
        let rows =
            (try? context.fetch(
                FetchDescriptor<StoredBolusDetail>(
                    predicate: #Predicate { $0.bolusId == id && $0.sourceID == sourceID })
            )) ?? []
        guard let row = rows.first else {
            context.insert(StoredBolusDetail(detail, sourceID: sourceID, recordedAt: recordedAt))
            return
        }
        let merged = row.detail.merging(detail)
        row.automatic = merged.automatic
        row.carbGrams = merged.carbGrams
        row.extended = merged.extended
        row.calculation = StoredBolusDetail.encoded(merged.calculation)
        row.phoneCalculation = StoredBolusDetail.encoded(merged.phoneCalculation)
        row.stopReason = merged.stopReason?.rawValue
        row.recordedAt = recordedAt
    }

    public func carbs(in range: ClosedRange<Date>) -> [(
        date: Date, grams: Double
    )] {
        let lo = range.lowerBound, hi = range.upperBound
        var desc = FetchDescriptor<StoredCarb>(predicate: #Predicate { $0.date >= lo && $0.date <= hi })
        desc.sortBy = [SortDescriptor(\.date)]
        return ((try? context.fetch(desc)) ?? []).map { (date: $0.date, grams: $0.grams) }
    }

    /// How far before a window a rate or a suspension in effect at its start is looked for. An older one
    /// isn't drawn: the records since may not have been fetched yet, and a gap is unknown, not that rate.
    public static let deliveryCarryIn: TimeInterval = 24 * 3600

    /// The delivery changes in `range`, oldest first, and the rate and the suspend or resume in effect at
    /// its start (from up to `deliveryCarryIn` before it), so the chart draws a rate or a suspension already
    /// under way from the window's edge.
    public func deliveryChanges(in range: ClosedRange<Date>) -> [DeliveryChange] {
        let lo = range.lowerBound, hi = range.upperBound
        let inRange = fetchChanges(FetchDescriptor(predicate: #Predicate { $0.date >= lo && $0.date <= hi }))
        let carried = inEffect(at: lo).filter { $0.date >= lo.addingTimeInterval(-Self.deliveryCarryIn) }
        return (carried.compactMap(Self.change) + inRange.compactMap(Self.change)).sorted { $0.date < $1.date }
    }

    /// Removes the delivery changes from `sourceID`, as when the pump they came from is forgotten or its
    /// log restarts.
    public func clearDeliveryChanges(sourceID: String) throws {
        try context.delete(model: StoredDeliveryChange.self, where: #Predicate { $0.sourceID == sourceID })
        try context.save()
    }

    /// The newest basal rate change and the newest suspend or resume before `date`.
    func inEffect(at date: Date) -> [StoredDeliveryChange] {
        let basal = DeliveryChange.Kind.basalRate.rawValue
        func newest(_ predicate: Predicate<StoredDeliveryChange>) -> StoredDeliveryChange? {
            var desc = FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.date, order: .reverse)])
            desc.fetchLimit = 1
            return fetchChanges(desc).first
        }
        return [
            newest(#Predicate { $0.date < date && $0.kind == basal }),
            newest(#Predicate { $0.date < date && $0.kind != basal })
        ].compactMap { $0 }
    }

    /// `inEffect(at:)` for one source, and throwing rather than leaving out a change that couldn't be read.
    nonisolated static func newestChanges(
        before date: Date, sourceID: String, context: ModelContext
    ) throws -> [StoredDeliveryChange] {
        let basal = DeliveryChange.Kind.basalRate.rawValue
        return try [
            #Predicate<StoredDeliveryChange> { $0.sourceID == sourceID && $0.date < date && $0.kind == basal },
            #Predicate<StoredDeliveryChange> { $0.sourceID == sourceID && $0.date < date && $0.kind != basal }
        ].compactMap { predicate in
            var desc = FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.date, order: .reverse)])
            desc.fetchLimit = 1
            return try context.fetch(desc).first
        }
    }

    private func fetchChanges(_ desc: FetchDescriptor<StoredDeliveryChange>) -> [StoredDeliveryChange] {
        var desc = desc
        if desc.sortBy.isEmpty { desc.sortBy = [SortDescriptor(\.date)] }
        return (try? context.fetch(desc)) ?? []
    }

    nonisolated static func change(_ s: StoredDeliveryChange) -> DeliveryChange? {
        DeliveryChange.Kind(rawValue: s.kind).map {
            DeliveryChange(
                date: s.date, kind: $0, unitsPerHour: s.unitsPerHour,
                source: s.source.flatMap(DeliveryChange.Source.init),
                stopReason: s.stopReason.flatMap(StopReason.init),
                record: PumpRecordID(serial: s.pumpSerial, sequence: s.sequence, pumpTime: s.pumpTime))
        }
    }

    /// Time-in-range / GMI / CV over the window, using faBolusCore's stats on the merged readings.
    public func statistics(in range: ClosedRange<Date>) -> GlucoseStatistics {
        GlucoseStatistics(readings: glucose(in: range))
    }

    // MARK: Retention / privacy

    public func glucoseCount() -> Int {
        (try? context.fetchCount(FetchDescriptor<StoredGlucose>())) ?? 0
    }

    /// Optional advanced auto-delete: drop glucose older than `date`. The basal rate and the suspend or
    /// resume in effect at `date` are kept, so a rate that hasn't changed since is still drawn.
    /// How long past the history cutoff a bolus detail is kept.
    static let detailRetentionMargin: TimeInterval = 12 * 60 * 60

    public func deleteGlucose(olderThan date: Date) {
        try? context.delete(model: StoredGlucose.self, where: #Predicate { $0.date < date })
        try? context.delete(model: StoredBolus.self, where: #Predicate { $0.date < date })
        try? context.delete(model: StoredCarb.self, where: #Predicate { $0.date < date })
        try? context.delete(model: StoredEquipmentChange.self, where: #Predicate { $0.date < date })
        try? context.delete(model: StoredPumpMarker.self, where: #Predicate { $0.date < date })
        try? context.delete(model: StoredPumpNotice.self, where: #Predicate { $0.date < date })
        // A detail is dated when its records arrived, which can be hours before its bolus completed (an
        // extended bolus runs up to 8 h), so it outlives the cutoff by a margin that covers that: a kept bolus
        // never loses the detail that says whether it had carbs.
        let detailCutoff = date.addingTimeInterval(-Self.detailRetentionMargin)
        try? context.delete(model: StoredBolusDetail.self, where: #Predicate { $0.recordedAt < detailCutoff })
        let kept = Set(inEffect(at: date).map(\.persistentModelID))
        for change in fetchChanges(FetchDescriptor(predicate: #Predicate { $0.date < date }))
        where !kept.contains(change.persistentModelID) {
            context.delete(change)
        }
        try? context.save()
    }

    /// Wipe all stored history (data-minimization / "Clear history").
    public func clear() {
        try? context.delete(model: StoredGlucose.self)
        try? context.delete(model: StoredBolus.self)
        try? context.delete(model: StoredCarb.self)
        try? context.delete(model: StoredDeliveryChange.self)
        try? context.delete(model: StoredHistoryEvent.self)
        try? context.delete(model: StoredBolusRecord.self)
        try? context.delete(model: StoredBolusDetail.self)
        try? context.delete(model: StoredEquipmentChange.self)
        try? context.delete(model: StoredPumpMarker.self)
        try? context.delete(model: StoredPumpNotice.self)
        try? context.save()
    }
}
