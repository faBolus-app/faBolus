import Foundation

/// What the Mac publishes on its service, and how a message is written on the link.
public enum LinkService {
    /// Notifications to the phone.
    public static let toPhone = UUID(uuidString: "B1E0C1D5-7B52-4C0E-8E39-6A1D2F5C9A47")!
    /// Writes to the Mac, each answered.
    public static let toMac = UUID(uuidString: "B1E0C1D6-7B52-4C0E-8E39-6A1D2F5C9A47")!
    /// The most either side puts in one chunk, whatever the radio offers.
    public static let maxChunk = 512

    /// Seconds on a clock that counts the device's sleep.
    public static var now: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
}

/// What the pairing screen of either side shows.
public enum PairingProgress: Sendable, Equatable {
    /// Waiting for the other device to begin pairing too.
    case looking
    /// Compare the code with the other device's.
    case compare(code: String, peerName: String)
    /// The user said yes here; the other device's answer hasn't come.
    case waitingForOther(code: String)
    case failed(String)

    public static func failure(_ error: PeerLinkError?) -> PairingProgress {
        switch error {
        case .otherVersion: return .failed("The two apps don't match. Update faBolus on both and pair again.")
        case nil: return .failed("The connection ended before pairing finished. Pair again.")
        default: return .failed("Pairing failed. Pair again, with both devices close together.")
        }
    }
}
