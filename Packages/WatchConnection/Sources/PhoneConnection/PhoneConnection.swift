import Connectivity
import Foundation
import RemoteClient
import RemoteProtocol

/// The watch's end of the link to the phone: a transport under `RemoteClient`. A message goes while the iPhone is near, and
/// wakes faBolus there; otherwise it isn't sent at all, so a bolus request can never arrive later by itself.
@MainActor
public final class PhoneConnection: ClientTransport {
    private let session: any ConnectivitySession
    private var handler: (@MainActor (ClientTransportEvent) -> Void)?
    private var toldConnected: Bool?
    /// What this watch may read of Dexcom's by itself.
    public var onDexcomAccess: (DexcomAccess) -> Void = { _ in }
    /// It may not read the sensor, as of this revision of that.
    public var onSensorEnded: (Int) -> Void = { _ in }

    public init(session: any ConnectivitySession) { self.session = session }

    public func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void) {
        self.handler = handler
        session.start { [weak self] in self?.take($0) }
    }

    private var isConnected: Bool {
        let state = session.state
        return state.activated && state.reachable
    }

    private func take(_ event: ConnectivityEvent) {
        switch event {
        case .stateChanged: report()
        case .received(let data):
            // It came from the phone just now, whatever was last said about the connection.
            report()
            if let wire = try? WireValue(json: data) { handler?(.received(wire)) }
        case .dexcomAccess(let access):
            report()
            onDexcomAccess(access)
        case .kept(let messages):
            if let ended = messages.accountEnded {
                onDexcomAccess(DexcomAccess(revision: ended, account: nil, readsSensor: messages.readsSensor))
            } else if let revision = messages.accessRevision, !messages.readsSensor {
                onSensorEnded(revision)
            }
            // The settings first: the status is judged by them. The status last: it has the face drawn.
            for data in [messages.config, messages.history, messages.status].compactMap({ $0 }) {
                if let wire = try? WireValue(json: data) { handler?(.kept(wire)) }
            }
        }
    }

    private func report() {
        let connected = isConnected
        guard connected != toldConnected else { return }
        toldConnected = connected
        handler?(.connected(connected))
    }

    public func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard isConnected else {
            report()
            return false
        }
        session.send(message.json) { [weak self] answered in
            completion(answered)
            if !answered { self?.report() }
        }
        return true
    }
}
