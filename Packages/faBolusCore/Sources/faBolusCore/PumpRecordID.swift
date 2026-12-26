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
        case cartridgeFilled, tubingFilled, cannulaFilled, sensorStarted
        /// The pump took up a sensor's session already running, perhaps the one it had.
        case sensorJoined
        case sensorStopped
    }

    public let date: Date
    public let kind: Kind
    /// Insulin put in the cartridge, or pushed through the tubing or the cannula. None of it went into the body.
    public let units: Double?
    public let record: PumpRecordID

    public init(date: Date, kind: Kind, units: Double? = nil, record: PumpRecordID) {
        self.date = date
        self.kind = kind
        self.units = units
        self.record = record
    }
}

/// The pump raised an alarm, an alert or a reminder, or it was answered or cleared, from its history.
public struct PumpNotice: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case alarm, alert
        /// A hardware fault. The pump has no record of one clearing.
        case malfunction
        /// The CGM's: a glucose alert, or one about the sensor or its transmitter.
        case cgmAlert
        /// One the user set. Dismissing it counts as acknowledging it.
        case reminder
    }

    public enum Step: Sendable, CaseIterable { case raised, acknowledged, snoozed, cleared }

    public let date: Date
    public let kind: Kind
    /// The pump's own number for it, within its kind.
    public let number: Int
    /// What it is called; nil for one with no known name.
    public let name: String?
    public let step: Step
    public var raised: Bool { step == .raised }
    public let record: PumpRecordID

    public init(date: Date, kind: Kind, number: Int, name: String?, step: Step, record: PumpRecordID) {
        self.date = date
        self.kind = kind
        self.number = number
        self.name = name
        self.step = step
        self.record = record
    }
}

/// Something else the pump's history says of the day: a fingerstick, a calibration, Control-IQ's mode changing, its
/// clock being set, or its battery charging.
public struct PumpMarker: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        /// A blood glucose typed into the pump, never one its calculator took from the CGM.
        case fingerstick
        /// The glucose a phone sent with a bolus. The record doesn't tell one typed there from the CGM's.
        case phoneGlucose
        case calibration
        /// Control-IQ went into this mode, or out of the others.
        case sleep, exercise, normal
        /// Its clock was set. Records from before it may be placed off by as much as it moved.
        case clockSet
        /// Control-IQ took over the insulin or let go of it (`control`).
        case controlChange
        /// Control-IQ's own bolus was refused. The pump doesn't say why.
        case autoBolusRejected
        case chargingStarted, chargingStopped
    }

    /// What Control-IQ may do with the insulin, by the names Tandem gives it.
    public enum Control: String, Sendable, CaseIterable {
        case none, openLoop, pining, closedLoop
    }

    public let date: Date
    public let kind: Kind
    /// Of a fingerstick, a phone's glucose or a calibration.
    public let mgdl: Int?
    /// How far the clock moved, back when negative.
    public let movedBySeconds: Int?
    /// What Control-IQ changed to, and from.
    public let control: Control?
    public let previousControl: Control?
    /// Of Sleep: its schedule began it, or the user did. `nil` when the record doesn't tell.
    public let bySchedule: Bool?
    /// Of Exercise, when it was set to end by itself.
    public let plannedMinutes: Int?
    public let record: PumpRecordID

    public init(
        date: Date, kind: Kind, mgdl: Int? = nil, movedBySeconds: Int? = nil, control: Control? = nil,
        previousControl: Control? = nil, bySchedule: Bool? = nil, plannedMinutes: Int? = nil, record: PumpRecordID
    ) {
        self.date = date
        self.kind = kind
        self.mgdl = mgdl
        self.movedBySeconds = movedBySeconds
        self.control = control
        self.previousControl = previousControl
        self.bySchedule = bySchedule
        self.plannedMinutes = plannedMinutes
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
    public var notices: [PumpNotice]

    public init(
        glucose: [Glucose] = [], boluses: [PumpBolus] = [], carbs: [CarbMarker] = [],
        deliveryChanges: [DeliveryChange] = [], equipmentChanges: [EquipmentChange] = [], markers: [PumpMarker] = [],
        notices: [PumpNotice] = []
    ) {
        self.glucose = glucose
        self.boluses = boluses
        self.carbs = carbs
        self.deliveryChanges = deliveryChanges
        self.equipmentChanges = equipmentChanges
        self.markers = markers
        self.notices = notices
    }
}
