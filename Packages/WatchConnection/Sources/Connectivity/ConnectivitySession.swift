import Foundation
import RemoteProtocol

/// What WatchConnectivity says about the other side, read together.
public struct ConnectivityState: Sendable, Hashable {
    /// The session has been activated: until then nothing else here is known.
    public var activated = false
    /// On the iPhone, a watch is paired. On the watch, always true.
    public var paired = false
    /// The other side's copy of the app is installed.
    public var installed = false
    /// A live message can go now. On the iPhone that needs the watch app open; on the watch, only the iPhone near, as a
    /// message wakes its app.
    public var reachable = false
    /// On the iPhone, a faBolus complication is on the watch's face, and how many more updates it may be sent today.
    public var complicationShown = false
    public var complicationUpdatesLeft = 0

    public init() {}
}

public enum ConnectivityEvent: Sendable {
    /// `ConnectivitySession.state` may have changed.
    case stateChanged
    /// A live message, just now.
    case received(Data)
    /// What the other side left to be found later. It says nothing about whether the other side is there now.
    case kept(KeptMessages)
    /// The iPhone's Dexcom Share sign-in for this watch, or its end.
    case login(GlucoseLogin)
}

/// The phone's latest status and its settings, left for a watch app that isn't open.
public struct KeptMessages: Sendable, Hashable {
    public var config: Data?
    public var status: Data
    /// The revision that took the watch's Dexcom Share sign-in back, said here too for a watch app that isn't open. A sign-in
    /// itself is only ever sent live, never left lying.
    public var loginEnded: Int?

    public init(config: Data?, status: Data, loginEnded: Int? = nil) {
        self.config = config
        self.status = status
        self.loginEnded = loginEnded
    }

    init?(_ dictionary: [String: Any]) {
        guard let status = dictionary["status"] as? Data else { return nil }
        self.init(
            config: dictionary["config"] as? Data, status: status, loginEnded: dictionary["loginEnded"] as? Int)
    }

    var dictionary: [String: Any] {
        var out: [String: Any] = ["status": status]
        if let config { out["config"] = config }
        if let loginEnded { out["loginEnded"] = loginEnded }
        return out
    }
}

/// WatchConnectivity's session, as much of it as the link uses.
@MainActor
public protocol ConnectivitySession: AnyObject {
    var state: ConnectivityState { get }
    /// Activates it. Called once.
    func start(_ handler: @escaping @MainActor (ConnectivityEvent) -> Void)
    /// Sends a live message, or fails: it is never queued. `completion` is called once, with whether the other side's app
    /// answered that it has it.
    func send(_ message: Data, completion: @escaping @MainActor (Bool) -> Void)
    /// The iPhone's sign-in for the watch, sent as a live message is.
    func send(_ login: GlucoseLogin, completion: @escaping @MainActor (Bool) -> Void)
    /// Leaves this for the watch app to find, in place of what was left before.
    func keep(_ messages: KeptMessages)
    /// Sends this to the watch for its complications, waking its app; counts against the day's updates.
    func updateComplication(_ messages: KeptMessages)
}

extension WireValue {
    /// As a message travels between the phone and the watch.
    public var json: Data {
        // A wire value is only ever JSON's own types, so this can't fail; an empty message reads as unreadable.
        (try? JSONSerialization.data(withJSONObject: foundation, options: [.fragmentsAllowed])) ?? Data()
    }
}
