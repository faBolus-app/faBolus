import Foundation
import SwiftData
import faBolusCore

// SwiftData persistence models. Each carries the SOURCE that produced it (its `GlucoseSourceDescriptor.id`
// or "pump") + that source's priority + when we recorded it, so multi-source data is de-duplicated by
// (priority, recency) on read — the higher-priority/import source wins, matching GlucoseArbiter.

@Model public final class StoredGlucose {
    public var date: Date
    public var mgdl: Int
    public var sourceID: String
    public var priority: Int
    public var recordedAt: Date
    /// The pump record it came from (`PumpRecordID`); nil for another source, or a row stored before it was kept.
    public var pumpSerial: Int?
    public var sequence: Int?
    public var pumpTime: Int?
    public init(
        date: Date, mgdl: Int, sourceID: String, priority: Int, recordedAt: Date, record: PumpRecordID? = nil
    ) {
        self.date = date
        self.mgdl = mgdl
        self.sourceID = sourceID
        self.priority = priority
        self.recordedAt = recordedAt
        pumpSerial = record.map { Int($0.pump) }
        sequence = record.map { Int($0.sequence) }
        pumpTime = record.map { Int($0.pumpTime) }
    }
}

@Model public final class StoredBolus {
    public var date: Date
    public var units: Double
    public var sourceID: String
    public var recordedAt: Date
    /// The pump's bolus ID; nil for a bolus stored before it was kept.
    public var bolusId: Int?
    /// The pump record it came from (`PumpRecordID`); nil for another source, or a row stored before it was kept.
    public var pumpSerial: Int?
    public var sequence: Int?
    public var pumpTime: Int?
    /// What was asked for; nil for a bolus stored before it was kept.
    public var requestedUnits: Double?
    public init(
        date: Date, units: Double, sourceID: String, recordedAt: Date, bolusId: Int? = nil,
        requestedUnits: Double? = nil, record: PumpRecordID? = nil
    ) {
        self.date = date
        self.units = units
        self.sourceID = sourceID
        self.recordedAt = recordedAt
        self.bolusId = bolusId
        self.requestedUnits = requestedUnits
        pumpSerial = record.map { Int($0.pump) }
        sequence = record.map { Int($0.sequence) }
        pumpTime = record.map { Int($0.pumpTime) }
    }
}

/// What the pump's history said about a bolus beyond its amount (`BolusDetail`), one row per source and
/// bolus ID, merged as its records arrive.
@Model public final class StoredBolusDetail {
    public var bolusId: Int
    public var sourceID: String
    public var automatic: Bool?
    public var carbGrams: Double?
    public var extended: Bool?
    /// `BolusCalculation`, encoded; nil when no request record named it, or for a row stored before it was kept.
    public var calculation: Data?
    public var phoneCalculation: Data?
    /// `StopReason`'s raw value. Nil when it wasn't cut short, or for a row stored before it was kept.
    public var stopReason: String?
    public var recordedAt: Date
    public init(_ detail: BolusDetail, sourceID: String, recordedAt: Date) {
        bolusId = detail.bolusId
        self.sourceID = sourceID
        automatic = detail.automatic
        carbGrams = detail.carbGrams
        extended = detail.extended
        calculation = Self.encoded(detail.calculation)
        phoneCalculation = Self.encoded(detail.phoneCalculation)
        stopReason = detail.stopReason?.rawValue
        self.recordedAt = recordedAt
    }

    static func encoded(_ calculation: BolusCalculation?) -> Data? {
        calculation.flatMap { try? JSONEncoder().encode($0) }
    }

    private static func decoded(_ data: Data?) -> BolusCalculation? {
        data.flatMap { try? JSONDecoder().decode(BolusCalculation.self, from: $0) }
    }

    var detail: BolusDetail {
        BolusDetail(
            bolusId: bolusId, automatic: automatic, carbGrams: carbGrams, extended: extended,
            calculation: Self.decoded(calculation), phoneCalculation: Self.decoded(phoneCalculation),
            stopReason: stopReason.flatMap(StopReason.init))
    }
}

@Model public final class StoredCarb {
    public var date: Date
    public var grams: Double
    public var sourceID: String
    public var recordedAt: Date
    /// The pump record it came from (`PumpRecordID`); nil for another source, or a row stored before it was kept.
    public var pumpSerial: Int?
    public var sequence: Int?
    public var pumpTime: Int?
    public init(date: Date, grams: Double, sourceID: String, recordedAt: Date, record: PumpRecordID? = nil) {
        self.date = date
        self.grams = grams
        self.sourceID = sourceID
        self.recordedAt = recordedAt
        pumpSerial = record.map { Int($0.pump) }
        sequence = record.map { Int($0.sequence) }
        pumpTime = record.map { Int($0.pumpTime) }
    }
}

/// A basal rate change, a suspend or a resume from pump history, for the chart's basal line.
@Model public final class StoredDeliveryChange {
    public var date: Date
    /// `DeliveryChange.Kind`'s raw value.
    public var kind: String
    public var unitsPerHour: Double
    /// `DeliveryChange.Source`'s raw value: who set the rate. Nil when the record doesn't say, or in an older row.
    public var source: String?
    /// `StopReason`'s raw value, of a suspend. Nil when the record doesn't say, or in an older row.
    public var stopReason: String?
    public var sourceID: String
    public var recordedAt: Date
    /// The pump record it came from (`PumpRecordID`); nil for another source, or a row stored before it was kept.
    public var pumpSerial: Int?
    public var sequence: Int?
    public var pumpTime: Int?
    public init(
        date: Date, kind: String, unitsPerHour: Double, source: String? = nil, stopReason: String? = nil,
        sourceID: String, recordedAt: Date, record: PumpRecordID? = nil
    ) {
        self.date = date
        self.kind = kind
        self.unitsPerHour = unitsPerHour
        self.source = source
        self.stopReason = stopReason
        self.sourceID = sourceID
        self.recordedAt = recordedAt
        pumpSerial = record.map { Int($0.pump) }
        sequence = record.map { Int($0.sequence) }
        pumpTime = record.map { Int($0.pumpTime) }
    }
}

/// A cartridge, tubing or cannula fill, or a sensor session's start or stop, from pump history.
@Model public final class StoredEquipmentChange {
    public var date: Date
    /// `EquipmentChange.Kind`'s raw value.
    public var kind: String
    public var units: Double?
    public var sourceID: String
    public var recordedAt: Date
    public var pumpSerial: Int
    public var sequence: Int
    public var pumpTime: Int
    public init(_ change: EquipmentChange, sourceID: String, recordedAt: Date) {
        date = change.date
        kind = change.kind.rawValue
        units = change.units
        self.sourceID = sourceID
        self.recordedAt = recordedAt
        pumpSerial = Int(change.record.pump)
        sequence = Int(change.record.sequence)
        pumpTime = Int(change.record.pumpTime)
    }
}

/// A fingerstick, a calibration, a change of Control-IQ's mode, the clock being set or charging, from pump history.
@Model public final class StoredPumpMarker {
    public var date: Date
    /// `PumpMarker.Kind`'s raw value.
    public var kind: String
    public var mgdl: Int?
    public var movedBySeconds: Int?
    /// `PumpMarker.Control`'s raw values.
    public var control: String?
    public var previousControl: String?
    /// How Sleep began and how long Exercise was set for. Nil in a row from before these were kept.
    public var bySchedule: Bool?
    public var plannedMinutes: Int?
    public var sourceID: String
    public var recordedAt: Date
    public var pumpSerial: Int
    public var sequence: Int
    public var pumpTime: Int
    public init(_ marker: PumpMarker, sourceID: String, recordedAt: Date) {
        date = marker.date
        kind = marker.kind.rawValue
        mgdl = marker.mgdl
        movedBySeconds = marker.movedBySeconds
        control = marker.control?.rawValue
        previousControl = marker.previousControl?.rawValue
        bySchedule = marker.bySchedule
        plannedMinutes = marker.plannedMinutes
        self.sourceID = sourceID
        self.recordedAt = recordedAt
        pumpSerial = Int(marker.record.pump)
        sequence = Int(marker.record.sequence)
        pumpTime = Int(marker.record.pumpTime)
    }
}

/// A pump alarm, alert or reminder raised, answered or cleared, from pump history.
@Model public final class StoredPumpNotice {
    public var date: Date
    /// `PumpNotice.Kind`'s raw value.
    public var kind: String
    public var number: Int
    public var name: String?
    public var raised: Bool
    /// It was acknowledged, or snoozed: neither raised nor cleared. Nil in a row from before these were kept.
    public var acknowledged: Bool?
    public var snoozed: Bool?
    public var sourceID: String
    public var recordedAt: Date
    public var pumpSerial: Int
    public var sequence: Int
    public var pumpTime: Int
    public init(_ notice: PumpNotice, sourceID: String, recordedAt: Date) {
        date = notice.date
        kind = notice.kind.rawValue
        number = notice.number
        name = notice.name
        raised = notice.raised
        acknowledged = notice.step == .acknowledged
        snoozed = notice.step == .snoozed
        self.sourceID = sourceID
        self.recordedAt = recordedAt
        pumpSerial = Int(notice.record.pump)
        sequence = Int(notice.record.sequence)
        pumpTime = Int(notice.record.pumpTime)
    }
}

/// One logbook entry from pump history, kept so the logbook comes back after a relaunch: history the
/// phone already holds isn't fetched from the pump again.
@Model public final class StoredHistoryEvent {
    /// The pump's sequence number.
    public var sequence: Int
    public var date: Date
    public var category: String
    public var title: String
    public var detail: String
    public var sourceID: String
    public init(sequence: Int, date: Date, category: String, title: String, detail: String, sourceID: String) {
        self.sequence = sequence
        self.date = date
        self.category = category
        self.title = title
        self.detail = detail
        self.sourceID = sourceID
    }
}

/// A completed bolus from pump history, by the pump's bolus ID, kept so an unknown bolus outcome can be
/// settled from history the phone already holds rather than by searching the pump's log again.
@Model public final class StoredBolusRecord {
    /// The pump's sequence number.
    public var sequence: Int
    public var bolusId: Int
    /// The pump's own clock when the record was written: its seconds since 2008.
    public var pumpTime: Int
    public var deliveredUnits: Double
    public var requestedUnits: Double
    public var sourceID: String
    public init(
        sequence: Int, bolusId: Int, pumpTime: Int, deliveredUnits: Double, requestedUnits: Double, sourceID: String
    ) {
        self.sequence = sequence
        self.bolusId = bolusId
        self.pumpTime = pumpTime
        self.deliveredUnits = deliveredUnits
        self.requestedUnits = requestedUnits
        self.sourceID = sourceID
    }
}

/// A completed bolus as pump history records it (`StoredBolusRecord`).
public struct PumpBolusRecord: Sendable, Equatable {
    public let sequence: UInt32
    public let bolusId: Int
    public let pumpTime: UInt32
    public let deliveredUnits: Double
    public let requestedUnits: Double
    public init(sequence: UInt32, bolusId: Int, pumpTime: UInt32, deliveredUnits: Double, requestedUnits: Double) {
        self.sequence = sequence
        self.bolusId = bolusId
        self.pumpTime = pumpTime
        self.deliveredUnits = deliveredUnits
        self.requestedUnits = requestedUnits
    }
}

extension PumpRecordID {
    /// The record a stored row names, or nil when the row names none.
    init?(serial: Int?, sequence: Int?, pumpTime: Int?) {
        guard let serial, let sequence, let pumpTime, let pump = UInt32(exactly: serial),
            let number = UInt32(exactly: sequence), let time = UInt32(exactly: pumpTime)
        else { return nil }
        self.init(pump: pump, sequence: number, pumpTime: time)
    }
}
