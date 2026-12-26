import Foundation

/// What the pump's calculator had for a bolus and what it worked out, from the records of its request. A value the
/// record leaves at 0 where 0 can't be meant is nil. For a copy of the pump's records only: no dose reads it.
public struct BolusCalculation: Sendable, Equatable, Codable {
    /// The glucose entered or taken from the CGM, mg/dL.
    public var glucose: Int?
    /// Active insulin at the time, units.
    public var insulinOnBoard: Double?
    /// Grams per unit.
    public var carbRatio: Double?
    /// mg/dL per unit.
    public var correctionFactor: Int?
    public var targetMgdl: Int?
    /// Units for the food. The correction can be below 0, which takes from it.
    public var foodUnits: Double?
    public var correctionUnits: Double?
    public var totalUnits: Double?
    /// The user changed the size it came to.
    public var overridden: Bool?
    public var correctionDeclined: Bool?
    /// It was sent from a phone. The pump's calculator took no part, so the record has no ratio, factor or target, and
    /// its 0 for active insulin can mean that the phone didn't say.
    public var fromPhone: Bool?
    /// The user typed the glucose, on what faBolus's own calculator used. The pump notes any glucose from a phone as typed.
    public var glucoseTyped: Bool?
    /// The serial of the pump the phone sent it to, on what faBolus's own calculator used: two pumps number their
    /// boluses alike.
    public var pump: UInt32?

    public init(
        glucose: Int? = nil, insulinOnBoard: Double? = nil, carbRatio: Double? = nil, correctionFactor: Int? = nil,
        targetMgdl: Int? = nil, foodUnits: Double? = nil, correctionUnits: Double? = nil, totalUnits: Double? = nil,
        overridden: Bool? = nil, correctionDeclined: Bool? = nil, fromPhone: Bool? = nil,
        glucoseTyped: Bool? = nil, pump: UInt32? = nil
    ) {
        self.glucose = glucose
        self.insulinOnBoard = insulinOnBoard
        self.carbRatio = carbRatio
        self.correctionFactor = correctionFactor
        self.targetMgdl = targetMgdl
        self.foodUnits = foodUnits
        self.correctionUnits = correctionUnits
        self.totalUnits = totalUnits
        self.overridden = overridden
        self.correctionDeclined = correctionDeclined
        self.fromPhone = fromPhone
        self.glucoseTyped = glucoseTyped
        self.pump = pump
    }

    /// The three records of a request each hold a part.
    public func merging(_ other: BolusCalculation) -> BolusCalculation {
        BolusCalculation(
            glucose: other.glucose ?? glucose, insulinOnBoard: other.insulinOnBoard ?? insulinOnBoard,
            carbRatio: other.carbRatio ?? carbRatio, correctionFactor: other.correctionFactor ?? correctionFactor,
            targetMgdl: other.targetMgdl ?? targetMgdl, foodUnits: other.foodUnits ?? foodUnits,
            correctionUnits: other.correctionUnits ?? correctionUnits, totalUnits: other.totalUnits ?? totalUnits,
            overridden: other.overridden ?? overridden,
            correctionDeclined: other.correctionDeclined ?? correctionDeclined,
            // Two of the records tell, and either may.
            fromPhone: fromPhone == true || other.fromPhone == true ? true : other.fromPhone ?? fromPhone,
            glucoseTyped: other.glucoseTyped ?? glucoseTyped, pump: other.pump ?? pump)
    }
}

/// What the pump's history says about one bolus beyond its amount, gathered by bolus ID from records that
/// can arrive in different syncs (the request and delivery records at its start, the completion at its end).
/// Each field is nil until a record names it.
public struct BolusDetail: Sendable, Equatable {
    public let bolusId: Int
    /// Control-IQ delivered it by itself (BolusDelivery's source 7, the logbook's auto-correction).
    public var automatic: Bool?
    /// The carbs entered with it in the pump's calculator. 0 when the request names none.
    public var carbGrams: Double?
    /// Part of it was extended (delivered later): its insulin went in over a span the history doesn't time.
    public var extended: Bool?
    public var calculation: BolusCalculation?
    /// What faBolus's own calculator used for a bolus it sent, which the pump's records don't say.
    public var phoneCalculation: BolusCalculation?
    /// Why it, or the later part of an extended one, was cut short.
    public var stopReason: StopReason?

    public init(
        bolusId: Int, automatic: Bool? = nil, carbGrams: Double? = nil, extended: Bool? = nil,
        calculation: BolusCalculation? = nil, phoneCalculation: BolusCalculation? = nil,
        stopReason: StopReason? = nil
    ) {
        self.bolusId = bolusId
        self.automatic = automatic
        self.carbGrams = carbGrams
        self.extended = extended
        self.calculation = calculation
        self.phoneCalculation = phoneCalculation
        self.stopReason = stopReason
    }

    /// This detail with `other`'s named fields added: a flag once true stays true, and the larger carb
    /// amount wins.
    public func merging(_ other: BolusDetail) -> BolusDetail {
        var merged = self
        if let a = other.automatic { merged.automatic = (automatic ?? false) || a }
        if let c = other.carbGrams { merged.carbGrams = max(carbGrams ?? 0, c) }
        if let e = other.extended { merged.extended = (extended ?? false) || e }
        if let c = other.calculation { merged.calculation = calculation?.merging(c) ?? c }
        merged.phoneCalculation = other.phoneCalculation ?? phoneCalculation
        merged.stopReason = other.stopReason ?? stopReason
        return merged
    }
}

/// A completed bolus from the pump's history, with whatever its detail records said.
public struct PumpBolus: Sendable, Equatable {
    /// When the pump logged it complete.
    public let date: Date
    public let units: Double
    public let bolusId: Int?
    public let detail: BolusDetail?
    /// What was asked for, when it was kept.
    public let requestedUnits: Double?
    /// The pump record it came from, when it was kept.
    public let record: PumpRecordID?

    public init(
        date: Date, units: Double, bolusId: Int?, detail: BolusDetail?, requestedUnits: Double? = nil,
        record: PumpRecordID? = nil
    ) {
        self.date = date
        self.units = units
        self.bolusId = bolusId
        self.detail = detail
        self.requestedUnits = requestedUnits
        self.record = record
    }
}
