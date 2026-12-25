import Foundation
import faBolusCore

/// The pump's state now, as Nightscout's `devicestatus`. Only the latest is ever sent, never one saved for later.
public struct NightscoutStatus: Encodable, Hashable, Sendable {
    public let at: Date
    public let model: String?
    public let insulinOnBoard: Double?
    public let reservoirUnits: Double?
    public let batteryPercent: Int?
    /// `nil` when neither what basal nor what a bolus is doing is known.
    public let isSuspended: Bool?
    public let isBolusing: Bool?

    /// `nil` when nothing in `state` is recent enough to say. A value past its window is left out: the site would show
    /// it as the pump's state now. The time is the oldest of the values sent, so none looks newer than it is.
    public init?(_ state: PumpState, freshness: FreshnessThresholds, now: Date) {
        var times: [Date] = []
        func fresh<Value>(_ observed: Observed<Value>?, _ window: TimeInterval) -> Value? {
            guard let observed, let value = observed.valueIfFresh(within: window, now: now) else { return nil }
            times.append(min(observed.agedFrom, now))
            return value
        }
        let window = freshness.pumpStatusStaleAfter
        insulinOnBoard = fresh(state.insulinOnBoard, freshness.insulinOnBoardStaleAfter).flatMap(UploadBuilder.amount)
        reservoirUnits = fresh(state.reservoirUnits, window).flatMap(UploadBuilder.amount)
        batteryPercent = fresh(state.battery, window)?.percent
        isSuspended = fresh(state.basalDeliveryState, window)?.isSuspended
        isBolusing = fresh(state.bolusState, window).map { $0 != .noBolus }
        guard insulinOnBoard != nil || reservoirUnits != nil || batteryPercent != nil || isSuspended != nil,
            let oldest = times.min()
        else { return nil }
        at = oldest
        model = state.model == .unknown ? nil : state.model.displayName
    }

    private enum CodingKeys: String, CodingKey {
        case device, pump
        case createdAt = "created_at"
    }
    private enum PumpKeys: String, CodingKey { case clock, manufacturer, model, iob, reservoir, battery, status }
    private enum ValueKeys: String, CodingKey { case iob, timestamp, percent, status, bolusing, suspended }

    public func encode(to encoder: any Encoder) throws {
        let time = NightscoutTime.text(at)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(nightscoutAuthor, forKey: .device)
        try c.encode(time, forKey: .createdAt)
        var pump = c.nestedContainer(keyedBy: PumpKeys.self, forKey: .pump)
        try pump.encode(time, forKey: .clock)
        try pump.encode("Tandem", forKey: .manufacturer)
        try pump.encodeIfPresent(model, forKey: .model)
        if let insulinOnBoard {
            var iob = pump.nestedContainer(keyedBy: ValueKeys.self, forKey: .iob)
            try iob.encode(insulinOnBoard, forKey: .iob)
            try iob.encode(time, forKey: .timestamp)
        }
        try pump.encodeIfPresent(reservoirUnits, forKey: .reservoir)
        if let batteryPercent {
            var battery = pump.nestedContainer(keyedBy: ValueKeys.self, forKey: .battery)
            try battery.encode(batteryPercent, forKey: .percent)
        }
        // Nightscout reads a status with neither flag as "normal", so an unknown one isn't sent.
        if let isSuspended {
            var status = pump.nestedContainer(keyedBy: ValueKeys.self, forKey: .status)
            try status.encode(isSuspended ? "suspended" : isBolusing == true ? "bolusing" : "normal", forKey: .status)
            try status.encode(isBolusing ?? false, forKey: .bolusing)
            try status.encode(isSuspended, forKey: .suspended)
        }
    }
}
