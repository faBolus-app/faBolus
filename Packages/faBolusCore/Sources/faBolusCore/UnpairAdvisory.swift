import Foundation

/// The warning before faBolus lets go of a pump that goes into pairing mode only on its charging pad (a Mobi,
/// which has no screen to start pairing from). Unpairing it, forgetting it in a reset, or pairing a different
/// pump in its place all leave it unpaired, and it can be paired again, to faBolus or to Tandem's app, only with
/// the pad at hand. Every one of those paths shows these words before anything is sent or forgotten. A pump
/// that pairs from its own screen gets none of them. Pure, so the words live in one place.
public enum UnpairAdvisory {
    /// Whether pairing this model again needs its charging pad.
    public static func requiresChargingBaseToRepair(_ model: PumpModel) -> Bool {
        model.capabilities.repairNeedsChargingPad
    }

    /// The model the unpair warning is for: the live one, or, when that is `.unknown` (disconnected, or the
    /// name has cleared), the stored offline signal, so a disconnected Mobi still warns about its pad.
    /// `storedIsMobi == nil` (never recorded) gives `.unknown`, and no warning.
    public static func resolvedModel(snapshotModel: PumpModel, storedIsMobi: Bool?) -> PumpModel {
        if snapshotModel != .unknown { return snapshotModel }
        switch storedIsMobi {
        case .some(true): return .mobi
        case .some(false): return .tslimX2
        case .none: return .unknown
        }
    }

    /// The warning, for a model that pairs again only on its charging pad; nil for one that pairs from its own
    /// screen, whose confirmations stay as they were.
    public static func chargingPadWarning(for model: PumpModel) -> String? {
        guard requiresChargingBaseToRepair(model) else { return nil }
        return "Pairing this pump again, to faBolus or to Tandem's app, needs its charging pad: only the pad puts "
            + "it into pairing mode. If the pad isn't with you, nothing can pair with the pump until you're back "
            + "with it."
    }

    /// Pairing a different pump in place of one that pairs again only on its charging pad: the question, what it
    /// does (before `chargingPadWarning`), and the button that answers it.
    public static let replaceTitle = "Pair a different pump?"
    public static let replaceBody =
        "faBolus tells the pump paired now to unpair from this phone, if it can reach it, then forgets it and "
        + "pairs the new one. If the new pump then doesn't pair, no pump will be paired."
    public static let replaceConfirm = "Pair the new pump"
}
