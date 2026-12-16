import Foundation

/// The unpair confirmation. A pump that can only be paired again on its charging pad (a Mobi) says so
/// before an unpair, every time: unpairing away from the pad leaves no way to reconnect until the user is
/// back at it. Pure, so the words live in one place.
public enum UnpairAdvisory {
    /// Whether pairing this model again needs its charging pad.
    public static func requiresChargingBaseToRepair(_ model: PumpModel) -> Bool {
        model.capabilities.repairNeedsChargingPad
    }

    /// The model the unpair warning is for: the live one, or, when that is `.unknown` (disconnected, or the
    /// name has cleared), the stored offline signal, so a disconnected Mobi still warns about its pad.
    /// `storedIsMobi == nil` (never recorded) gives `.unknown`, and the plain note.
    public static func resolvedModel(snapshotModel: PumpModel, storedIsMobi: Bool?) -> PumpModel {
        if snapshotModel != .unknown { return snapshotModel }
        switch storedIsMobi {
        case .some(true): return .mobi
        case .some(false): return .tslimX2
        case .none: return .unknown
        }
    }

    /// The unpair confirmation for a model: the charging-pad warning when pairing again needs it, else a
    /// plain note.
    public static func confirmationMessage(for model: PumpModel) -> String {
        if requiresChargingBaseToRepair(model) {
            return "This forgets the pump pairing. A Tandem Mobi can only be paired again on its charging "
                + "base — you won't be able to reconnect while away from it. Unpair anyway?"
        }
        return "This forgets the pump pairing. You'll re-pair from the pump's Bluetooth screen. Unpair anyway?"
    }
}
