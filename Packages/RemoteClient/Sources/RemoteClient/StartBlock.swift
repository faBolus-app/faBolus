import RemoteProtocol

/// Why a bolus can't be started from this remote now.
public enum StartBlock: Sendable, Hashable {
    case phoneTooOld, remoteTooOld
    /// No Bluetooth connection to the iPhone.
    case phoneNotConnected
    /// Connected, and faBolus hasn't answered lately.
    case phoneNotAnswering
    /// faBolus's messages arrive but it answers none of ours.
    case phoneCantHear
    case off, readOnly
    /// This remote's own request is still going.
    case requestGoing
    /// The phone's reason, or `nil` for one this build doesn't name.
    case phone(BolusBlockToken)
}
