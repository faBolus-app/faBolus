import Foundation
import RemoteProtocol

public enum ClientTransportEvent: Sendable {
    /// Whether a message can reach the phone now: connected, and the phone shown to be the paired one.
    case connected(Bool)
    case received(WireValue)
    /// Something the phone left earlier for this side to find. It shows what was so then, and never that the phone is
    /// there now.
    case kept(WireValue)
}

/// A way to reach the phone. Authentication and order are the transport's: only the paired phone's messages come
/// through, each once and in the order sent.
@MainActor
public protocol ClientTransport: AnyObject {
    func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void)
    /// Hands a message over. False when there's no connection, and nothing goes. Otherwise `completion` says
    /// whether it reached the phone's radio; not that faBolus read it.
    func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool
}

/// Where the open bolus request is kept, so a remote that quits still asks about it and never forgets that the
/// user cancelled it.
@MainActor
public protocol ClientStore: AnyObject {
    func loadRequest() -> Data?
    /// `nil` removes it.
    func saveRequest(_ data: Data?)
}
