import Foundation

/// Insulin delivered, as the insulin math takes it: a bolus at a time, or basal over a span, with the model
/// its action follows. faBolus's own value type for `InsulinDose`.
public struct InsulinDelivery: InsulinDose, Sendable {
    public let deliveryType: InsulinDeliveryType
    public let startDate: Date
    public let endDate: Date
    /// Units.
    public let volume: Double
    public let insulinModel: InsulinModel

    public init(
        deliveryType: InsulinDeliveryType, startDate: Date, endDate: Date, volume: Double,
        insulinModel: InsulinModel = ExponentialInsulinModelPreset.rapidActingAdult
    ) {
        self.deliveryType = deliveryType
        self.startDate = startDate
        self.endDate = endDate
        self.volume = volume
        self.insulinModel = insulinModel
    }

    /// A bolus, its insulin counted at one time.
    public static func bolus(
        at date: Date, units: Double, model: InsulinModel = ExponentialInsulinModelPreset.rapidActingAdult
    )
        -> InsulinDelivery
    {
        InsulinDelivery(deliveryType: .bolus, startDate: date, endDate: date, volume: units, insulinModel: model)
    }

    /// Basal delivered at a constant rate from `start` to `end`.
    public static func basal(
        from start: Date, to end: Date, unitsPerHour: Double,
        model: InsulinModel = ExponentialInsulinModelPreset.rapidActingAdult
    ) -> InsulinDelivery {
        InsulinDelivery(
            deliveryType: .basal, startDate: start, endDate: end,
            volume: unitsPerHour * end.timeIntervalSince(start) / 3600, insulinModel: model)
    }
}
