import Foundation
import HistoryStore
import faBolusCore

/// Pump history into faBolus's history store. Glucose goes in at the pump's priority, below an
/// independent CGM source, as the old app ranked them; a save that fails throws, so the session fetches
/// the records again.
public struct HistoryStoreSink: PumpHistorySink {
    public static let sourceID = "pump"
    public static let glucosePriority = 50

    private let store: GlucoseHistoryStore
    /// Takes every record as the pump sent it, when the user wants them kept. It says for itself when it couldn't: that
    /// must never hold back the history, which a bolus's outcome may be waiting for.
    private let keepLog: (@Sendable (_ records: [[UInt8]], _ pump: UInt32) async -> Void)?
    /// Told of each batch once it is saved.
    private let saved: (@Sendable (PumpHistoryBatch) async -> Void)?
    /// Where the records of a read back to a date go until they are done with.
    private let readBack: PumpLogFile?

    public init(
        store: GlucoseHistoryStore, readBack: PumpLogFile? = nil,
        saved: (@Sendable (PumpHistoryBatch) async -> Void)? = nil,
        keepLog: (@Sendable (_ records: [[UInt8]], _ pump: UInt32) async -> Void)? = nil
    ) {
        self.store = store
        self.readBack = readBack
        self.saved = saved
        self.keepLog = keepLog
    }

    public func record(_ batch: PumpHistoryBatch) async throws {
        if let keepLog, let pump = batch.pump, !batch.log.isEmpty { await keepLog(batch.log, pump) }
        guard !batch.saysNothing else {
            await saved?(batch)
            return
        }
        let store = self.store
        try await MainActor.run {
            try store.ingestPumpHistory(
                glucose: batch.glucose, boluses: batch.boluses,
                carbs: batch.carbs, deliveryChanges: batch.deliveryChanges, equipmentChanges: batch.equipmentChanges,
                markers: batch.markers, notices: batch.notices, events: batch.events,
                eventLimit: PumpSession.logbookLimit,
                bolusRecords: batch.completedBoluses, bolusDetails: batch.bolusDetails,
                sourceID: Self.sourceID, glucosePriority: Self.glucosePriority)
        }
        await saved?(batch)
    }

    public func keepReadBack(_ records: [[UInt8]], pump: UInt32) async throws {
        guard let readBack else { throw CocoaError(.featureUnsupported) }
        try await readBack.add(records, pump: pump)
    }

    public func dropReadBack() async {
        do { try await readBack?.remove() } catch {
            AppErrors.note("read-back not deleted", error)
        }
    }

    /// A failed read is logged and shows as an empty logbook; the history itself isn't fetched again.
    public func loadEvents(limit: Int) async -> [HistoryEvent] {
        let store = self.store
        return await MainActor.run {
            do { return try store.historyEvents(sourceID: Self.sourceID, limit: limit) } catch {
                AppErrors.note("logbook not read", error)
                return []
            }
        }
    }

    public func newestSequence(of pump: UInt32) async throws -> UInt32? {
        let store = self.store
        return try await MainActor.run {
            do { return try store.newestSequence(of: pump, sourceID: Self.sourceID) } catch {
                AppErrors.note("newest record not read", error)
                throw error
            }
        }
    }

    /// A failed read is logged and holds nothing: an unknown outcome is then searched for on the pump.
    public func completedBoluses() async -> [HistoryBolus] {
        let store = self.store
        return await MainActor.run {
            do { return try store.bolusRecords(sourceID: Self.sourceID) } catch {
                AppErrors.note("bolus records not read", error)
                return []
            }
        }
    }

    /// A failed delete is logged and left: what it held stays until the next forget or a clear of the store.
    /// The completed-bolus records go first, each clear on its own, so another pump's (or a restarted log's)
    /// bolus IDs can't be taken for this one's even when another clear fails; the basal changes go too, so
    /// its rate isn't drawn as this one's.
    public func clearEvents() async {
        let store = self.store
        await MainActor.run {
            let clears: [(String, () throws -> Void)] = [
                ("bolus records", { try store.clearBolusRecords(sourceID: Self.sourceID) }),
                ("logbook", { try store.clearHistoryEvents(sourceID: Self.sourceID) }),
                ("basal changes", { try store.clearDeliveryChanges(sourceID: Self.sourceID) })
            ]
            for (what, clear) in clears {
                do { try clear() } catch {
                    AppErrors.note("\(what) not cleared", error)
                }
            }
        }
    }
}
