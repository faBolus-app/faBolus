// WatchConnectivity itself. It converts the session's callbacks to events and keeps nothing: what they mean is
// AppleWatchTransport's and PhoneConnection's.

#if canImport(WatchConnectivity)
import Foundation
import WatchConnectivity
import os

@MainActor
public final class SystemConnectivity: NSObject, ConnectivitySession {
    nonisolated private static let messageKey = "message"
    nonisolated private static let accessKey = "dexcomAccess"
    private var handler: (@MainActor (ConnectivityEvent) -> Void)?
    private let log = Logger(subsystem: "com.fabolus.app", category: "WatchConnectivity")

    private var session: WCSession { .default }

    public var state: ConnectivityState {
        guard WCSession.isSupported() else { return ConnectivityState() }
        var state = ConnectivityState()
        state.activated = session.activationState == .activated
        guard state.activated else { return state }
        state.reachable = session.isReachable
        #if os(iOS)
        state.paired = session.isPaired
        state.installed = session.isWatchAppInstalled
        state.complicationShown = session.isComplicationEnabled
        state.complicationUpdatesLeft = session.remainingComplicationUserInfoTransfers
        #else
        state.paired = true
        state.installed = session.isCompanionAppInstalled
        #endif
        return state
    }

    public func start(_ handler: @escaping @MainActor (ConnectivityEvent) -> Void) {
        self.handler = handler
        guard WCSession.isSupported() else { return }
        session.delegate = self
        session.activate()
    }

    public func send(_ message: Data, completion: @escaping @MainActor (Bool) -> Void) {
        send([Self.messageKey: message], completion)
    }

    public func send(_ access: DexcomAccess, completion: @escaping @MainActor (Bool) -> Void) {
        guard let data = try? JSONEncoder().encode(access) else { return completion(false) }
        send([Self.accessKey: data], completion)
    }

    private func send(_ message: [String: Any], _ completion: @escaping @MainActor (Bool) -> Void) {
        // Both come on WatchConnectivity's own queue, and only one of them comes. `@Sendable` keeps them off the main
        // actor: its header doesn't say where they come, and one taken for the main actor's stops the app as it is called.
        session.sendMessage(message) { @Sendable _ in
            Self.onMain { completion(true) }
        } errorHandler: { @Sendable [log] error in
            log.notice("a message wasn't answered: \((error as NSError).code)")
            Self.onMain { completion(false) }
        }
    }

    public func keep(_ messages: KeptMessages) {
        do {
            try session.updateApplicationContext(messages.dictionary)
        } catch {
            log.notice("the latest status wasn't kept: \((error as NSError).code)")
        }
    }

    public func updateComplication(_ messages: KeptMessages) {
        #if os(iOS)
        session.transferCurrentComplicationUserInfo(messages.dictionary)
        #endif
    }

    /// In the order called, which hopping by a task for each doesn't promise.
    nonisolated private static func onMain(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }

    nonisolated private func report(_ event: ConnectivityEvent) {
        Self.onMain { self.handler?(event) }
    }
}

extension SystemConnectivity: WCSessionDelegate {
    nonisolated public func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?
    ) {
        report(.stateChanged)
        // Left while this app wasn't running: the system hands it over only when asked.
        if let kept = KeptMessages(session.receivedApplicationContext) { report(.kept(kept)) }
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) { report(.stateChanged) }

    nonisolated public func session(
        _ session: WCSession, didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let access = (message[Self.accessKey] as? Data).flatMap {
            try? JSONDecoder().decode(DexcomAccess.self, from: $0)
        }
        let event = access.map(ConnectivityEvent.dexcomAccess) ?? .received(message[Self.messageKey] as? Data ?? Data())
        // Called once, after the app has the message, and used nowhere else.
        nonisolated(unsafe) let reply = replyHandler
        Self.onMain {
            self.handler?(event)
            reply([:])
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        if let kept = KeptMessages(context) { report(.kept(kept)) }
    }

    nonisolated public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if let kept = KeptMessages(userInfo) { report(.kept(kept)) }
    }

    #if os(iOS)
    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) { report(.stateChanged) }
    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) { report(.stateChanged) }

    /// Another watch is being switched to: the session is activated again for it.
    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        report(.stateChanged)
        Self.onMain { self.session.activate() }
    }
    #else
    nonisolated public func sessionCompanionAppInstalledDidChange(_ session: WCSession) { report(.stateChanged) }
    #endif
}
#endif
