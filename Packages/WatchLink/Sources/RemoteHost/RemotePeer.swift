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
    /// Which place a Mac has; `nil` for another remote.
    public let macSlot: Int?

    /// The Garmin watch.
    public static let watch = RemotePeer(
        id: "garmin", surface: .garmin, filePrefix: "watch", appName: "the watch app", macSlot: nil)
    /// The Mac in one of the iPhone's places for one, whichever Mac that is, as `watch` is whichever watch is chosen: a
    /// dose sent again from its replacement is still caught as a repeat. Each place has its own name in the ledger, files
    /// and bolus switch, so no Mac answers for another. The first has the names from when there was only one.
    public static func mac(_ slot: Int) -> RemotePeer {
        let name = slot == 0 ? "mac" : "mac-\(slot + 1)"
        return RemotePeer(id: name, surface: .mac, filePrefix: name, appName: "the Mac app", macSlot: slot)
    }
    /// How many places for a Mac an iPhone has.
    public static let macPlaces = 4
    /// The paired Apple Watch, whichever one it is, as `watch` is. It can be used beside a Garmin.
    public static let appleWatch = RemotePeer(
        id: "apple-watch", surface: .appleWatch, filePrefix: "apple-watch", appName: "faBolus on the Apple Watch",
        macSlot: nil)
    /// Every remote there is, with every place for a Mac.
    public static let all = [watch, appleWatch] + (0..<macPlaces).map(mac)
}
