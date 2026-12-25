import RemoteClient
import RemoteProtocol

extension StartBlock {
    /// Why, as the Mac says it.
    public func text(noPumpScreen: Bool) -> String {
        switch self {
        case .phoneTooOld: return "Update faBolus on the iPhone"
        case .remoteTooOld: return "Update the Mac app"
        case .phoneNotConnected: return "iPhone not connected"
        case .phoneNotAnswering: return "No answer from faBolus on the iPhone"
        case .phoneCantHear: return "The iPhone can't hear this Mac"
        case .off, .phone(.watchBolusOff): return "Bolusing from the Mac is off. Turn it on in faBolus on the iPhone."
        case .readOnly, .phone(.readOnly): return "Read-only"
        case .requestGoing, .phone(.bolusInProgress): return "Bolus in progress"
        case .phone(.pumpNotConnected): return "Pump not connected"
        case .phone(.cartridgeNotReady): return "Cartridge not ready"
        case .phone(.pumpCannotBolus): return "This pump can't bolus from faBolus"
        case .phone(.outcomeUnknown):
            return noPumpScreen ? "Review the last bolus first" : "Check the last bolus on the pump"
        case .phone(.deliveryLocked): return "faBolus can't record a bolus. Open it on the iPhone."
        case .phone(.remoteBolusNotOffered): return "Bolus from faBolus on the iPhone"
        }
    }
}
