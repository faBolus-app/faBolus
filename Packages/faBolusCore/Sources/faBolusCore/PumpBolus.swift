import Foundation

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

    public init(bolusId: Int, automatic: Bool? = nil, carbGrams: Double? = nil, extended: Bool? = nil) {
        self.bolusId = bolusId
        self.automatic = automatic
        self.carbGrams = carbGrams
        self.extended = extended
    }

    /// This detail with `other`'s named fields added: a flag once true stays true, and the larger carb
    /// amount wins.
    public func merging(_ other: BolusDetail) -> BolusDetail {
        var merged = self
        if let a = other.automatic { merged.automatic = (automatic ?? false) || a }
        if let c = other.carbGrams { merged.carbGrams = max(carbGrams ?? 0, c) }
        if let e = other.extended { merged.extended = (extended ?? false) || e }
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
