import Foundation

/// Which record in which pump's history a stored value came from. It never changes, however often the record is
/// read again, where the phone time a record is placed at can move by a fraction of a second with the clock anchor.
///
/// The serial is part of it: two pumps number their records alike, and what an earlier pump recorded stays on the
/// phone after another is paired. The pump's own time is too, because a pump whose log restarts numbers from the
/// start again.
public struct PumpRecordID: Sendable, Hashable, Codable {
    /// The pump's serial number.
    public let pump: UInt32
    public let sequence: UInt32
    /// The pump's own clock when it wrote the record: its seconds since 2008.
    public let pumpTime: UInt32

    public init(pump: UInt32, sequence: UInt32, pumpTime: UInt32) {
        self.pump = pump
        self.sequence = sequence
        self.pumpTime = pumpTime
    }
}

/// Carbs entered on the pump, or sent to it with a bolus, from its history.
public struct CarbMarker: Sendable, Equatable {
    public let date: Date
    public let grams: Double
    public let record: PumpRecordID?

    public init(date: Date, grams: Double, record: PumpRecordID? = nil) {
        self.date = date
        self.grams = grams
        self.record = record
    }
}

/// Something on the pump or the body that was changed, from the pump's history.
public struct EquipmentChange: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case cartridgeFilled, cannulaFilled, sensorStarted
    }

    public let date: Date
    public let kind: Kind
    public let record: PumpRecordID

    public init(date: Date, kind: Kind, record: PumpRecordID) {
        self.date = date
        self.kind = kind
        self.record = record
    }
}

/// Something else the pump's history says of the day: a fingerstick, a calibration, or Control-IQ's mode changing.
public struct PumpMarker: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        /// A blood glucose typed in, never one the calculator took from the CGM.
        case fingerstick
        case calibration
        /// Control-IQ went into this mode, or out of the others.
        case sleep, exercise, normal
    }

    public let date: Date
    public let kind: Kind
    /// Of a fingerstick or a calibration.
    public let mgdl: Int?
    public let record: PumpRecordID

    public init(date: Date, kind: Kind, mgdl: Int? = nil, record: PumpRecordID) {
        self.date = date
        self.kind = kind
        self.mgdl = mgdl
        self.record = record
    }
}

/// What the phone holds of the pumps' own records, each with the record it came from and once however often it was
/// read. Oldest first. A value stored before records were kept has none, and isn't here, apart from a delivery change:
/// a rate that ended there didn't go on.
public struct PumpRecords: Sendable, Equatable {
    public struct Glucose: Sendable, Equatable {
        public let date: Date
        public let mgdl: Int
        public let record: PumpRecordID

        public init(date: Date, mgdl: Int, record: PumpRecordID) {
            self.date = date
            self.mgdl = mgdl
            self.record = record
        }
    }

    public var glucose: [Glucose]
    public var boluses: [PumpBolus]
    public var carbs: [CarbMarker]
    /// The rate and the suspend or resume in effect at the window's start come first.
    public var deliveryChanges: [DeliveryChange]
    public var equipmentChanges: [EquipmentChange]
    public var markers: [PumpMarker]

    public init(
        glucose: [Glucose] = [], boluses: [PumpBolus] = [], carbs: [CarbMarker] = [],
        deliveryChanges: [DeliveryChange] = [], equipmentChanges: [EquipmentChange] = [], markers: [PumpMarker] = []
    ) {
        self.glucose = glucose
        self.boluses = boluses
        self.carbs = carbs
        self.deliveryChanges = deliveryChanges
        self.equipmentChanges = equipmentChanges
        self.markers = markers
    }
}
