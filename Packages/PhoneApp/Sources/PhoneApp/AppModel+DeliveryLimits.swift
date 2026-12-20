import Foundation
import faBolusCore

/// How a save of the delivery limits went, in faBolus's words.
public struct DeliveryLimitsResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
    /// A write reached the pump, whatever it answered; false when a check or the policy stopped the save first.
    public let sent: Bool
    /// The pump's max bolus (milliunits) and basal limit (milliunits an hour) as the reads after the writes
    /// reported them; nil for a limit not written, or whose read didn't come back. The app's mirrored pump state
    /// can lag these.
    public let maxBolusMilliunits: Int?
    public let basalLimitMilliunits: Int?

    public init(
        succeeded: Bool, message: String, sent: Bool = true, maxBolusMilliunits: Int? = nil,
        basalLimitMilliunits: Int? = nil
    ) {
        self.succeeded = succeeded
        self.message = message
        self.sent = sent
        self.maxBolusMilliunits = maxBolusMilliunits
        self.basalLimitMilliunits = basalLimitMilliunits
    }
}

// MARK: - Delivery limits

extension AppModel {
    /// The pump's max bolus and basal limit are set from the phone: a pump managed that way. Never a t:slim, whose
    /// limits are on its own screen.
    public var offersDeliveryLimits: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.deliveryLimits)
    }

    /// The pump's max bolus setting, milliunits, as it last reported it.
    public var maxBolusLimitMilliunits: Int? { pump.maxBolusUnits.map { Int(($0.value * 1000).rounded()) } }

    /// The highest basal of any segment of any profile, from the last read of every profile: the lowest basal limit
    /// the screen takes. Nil before the profiles are read, or when no segment has a basal.
    public var highestProfileBasalMilliunits: Int? {
        personalProfiles.flatMap { DeliveryLimits.highestBasalMilliunits(in: $0) }
    }

    /// Sends a change of the delivery limits through the policy, then says how it went from the pump's answers and
    /// the reads after them: what the pump has, never what was asked for.
    public func saveDeliveryLimits(_ change: DeliveryLimitsChange) async -> DeliveryLimitsResult {
        guard offersDeliveryLimits,
            AccessPolicy.evaluate(.editDeliveryLimits, surface: .phoneUI, context: access).allowed
        else { return DeliveryLimitsResult(succeeded: false, message: DeliveryLimitsCopy.notSent, sent: false) }
        let write = await session.setDeliveryLimits(change)
        if let refusal = write.refusal {
            return DeliveryLimitsResult(
                succeeded: false, message: DeliveryLimitsCopy.refusal(refusal) ?? DeliveryLimitsCopy.notSent,
                sent: false)
        }
        return Self.deliveryLimitsResult(write)
    }

    /// The words for each way the two writes can end. The max bolus is sent only after the basal limit is taken.
    static func deliveryLimitsResult(_ write: DeliveryLimitsWrite) -> DeliveryLimitsResult {
        let outcomes = [write.basalLimit, write.maxBolus].compactMap { $0 }
        // The session's own checks held the save back (a bolus it follows or a dose being prepared, another save).
        if outcomes.isEmpty {
            return DeliveryLimitsResult(succeeded: false, message: DeliveryLimitsCopy.notSentBusy, sent: false)
        }
        let sent = outcomes.contains { $0 != .notSent }
        if outcomes.allSatisfy({ $0 == .accepted }) {
            return DeliveryLimitsResult(
                succeeded: true,
                message: DeliveryLimitsCopy.saved(
                    maxBolusMilliunits: write.reportedMaxBolusMilliunits,
                    basalLimitMilliunits: write.reportedBasalLimitMilliunits),
                maxBolusMilliunits: write.reportedMaxBolusMilliunits,
                basalLimitMilliunits: write.reportedBasalLimitMilliunits)
        }
        let message: String
        switch (write.basalLimit, write.maxBolus) {
        case (.unconfirmed, _), (_, .unconfirmed): message = DeliveryLimitsCopy.unconfirmed
        case (.accepted, _): message = DeliveryLimitsCopy.basalSavedMaxBolusNot
        case (.refused, .some(_)): message = DeliveryLimitsCopy.basalNotSaved
        case (.refused, nil), (nil, .refused): message = DeliveryLimitsCopy.notSaved
        default: message = DeliveryLimitsCopy.notSent
        }
        return DeliveryLimitsResult(
            succeeded: false, message: message, sent: sent, maxBolusMilliunits: write.reportedMaxBolusMilliunits,
            basalLimitMilliunits: write.reportedBasalLimitMilliunits)
    }
}
