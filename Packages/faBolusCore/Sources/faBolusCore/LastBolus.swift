import Foundation

/// The last bolus the phone knows of, from two sources. The pump's status is asked for its last bolus only
/// after a bolus the phone delivered, and gives the units asked for and the units that went in. The pump's
/// history, which the phone syncs every minute and after each bolus notice, holds every bolus, the ones given
/// on the pump's own screen too, with the units that went in, at the time the pump recorded it. The newer one
/// is the last bolus.
///
/// A history record at or after the status bolus's start may be that bolus finishing, or a later bolus of the
/// same size given on the pump. Time and units can't tell them apart, and missing a later bolus is worse than
/// losing the units asked for, so the history's record is taken.
public struct LastBolus: Sendable, Hashable {
    public var at: Date
    /// The units that went in, or the units asked for until the pump says.
    public var units: Double
    /// Only from the pump's status.
    public var programmedUnits: Double?
    public var deliveredUnits: Double?
    public var fromHistory: Bool

    public init(at: Date, units: Double, programmedUnits: Double?, deliveredUnits: Double?, fromHistory: Bool) {
        self.at = at
        self.units = units
        self.programmedUnits = programmedUnits
        self.deliveredUnits = deliveredUnits
        self.fromHistory = fromHistory
    }

    /// How far before the status bolus's start a history record still counts as at or after it: the pump
    /// clock anchor moves the two times by up to a second or so (the history store's 2-second slack).
    public static let clockSlack: TimeInterval = 2

    public static func newest(status: DoseEntry?, history: RecordedBolus?) -> LastBolus? {
        if let history, status.map({ history.at.timeIntervalSince($0.startDate) >= -clockSlack }) ?? true {
            return LastBolus(
                at: history.at, units: history.units, programmedUnits: nil, deliveredUnits: history.units,
                fromHistory: true)
        }
        guard let status else { return nil }
        return LastBolus(
            at: status.startDate, units: status.deliveredUnits ?? status.programmedUnits,
            programmedUnits: status.programmedUnits, deliveredUnits: status.deliveredUnits, fromHistory: false)
    }

    /// The newest of the chart's history boluses, none dated in the future of `now` beyond clock skew.
    public static func newestRecord(_ boluses: [BolusMarker], now: Date) -> RecordedBolus? {
        boluses.filter { $0.date <= now.addingTimeInterval(GlucoseFreshness.futureSkewTolerance) }
            .max { $0.date < $1.date }.map { RecordedBolus(at: $0.date, units: $0.units) }
    }
}

/// A bolus as the pump's history recorded it: when, and the units that went in. A value, compared and stored
/// by its time and units; the chart's `BolusMarker` carries an identity of its own for drawing, so two markers
/// for one bolus aren't equal.
public struct RecordedBolus: Codable, Sendable, Hashable {
    public var at: Date
    public var units: Double

    public init(at: Date, units: Double) {
        self.at = at
        self.units = units
    }

    /// Recorded by `now`: not dated in its future beyond clock skew, which a pump clock set ahead would give.
    public func isRecorded(asOf now: Date) -> Bool {
        at <= now.addingTimeInterval(GlucoseFreshness.futureSkewTolerance)
    }
}
