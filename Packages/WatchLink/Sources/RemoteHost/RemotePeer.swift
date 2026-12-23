import Foundation
import faBolusCore

/// Which remote a host answers: its name in the bolus ledger, the surface the access policy judges it by, and
/// the files its host keeps. One value, so a remote can't be judged by another's bolus switch or share its
/// ledger entries.
public struct RemotePeer: Sendable, Hashable {
    /// The remote's name in the ledger (`RemoteBolusLedger.Key.peerId`).
    public let id: String
    public let surface: AccessPolicy.Surface
    /// How the names of its saved files begin.
    let filePrefix: String
    /// What its app is called in a message that asks for an update.
    let appName: String

    /// The Garmin watch.
    public static let watch = RemotePeer(id: "garmin", surface: .garmin, filePrefix: "watch", appName: "the watch app")
    /// The paired Mac, whichever one it is, as `watch` is whichever watch is chosen: one is paired at a time, and
    /// a dose sent again from its replacement is still caught as a repeat.
    public static let mac = RemotePeer(id: "mac", surface: .mac, filePrefix: "mac", appName: "the Mac app")
    /// The paired Pebble, as `mac` is the paired Mac. It can be used beside a Garmin.
    public static let pebble = RemotePeer(
        id: "pebble", surface: .pebble, filePrefix: "pebble", appName: "faBolus on the Pebble")
    /// Every remote there is.
    public static let all = [watch, mac, pebble]
}
