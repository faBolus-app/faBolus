import Foundation
import os

/// Where every package says that something of its own went wrong. Each goes to iOS's log, and to the app's event log
/// (`EventLog`), which outlasts a restart. The app takes them with `deliver`; those from before it does are held for it.
public enum AppErrors {
    public struct Entry: Sendable, Equatable {
        public let date: Date
        public let text: String
    }

    private struct State {
        var held: [Entry] = []
        var deliver: (@Sendable (Entry) -> Void)?
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let log = Logger(subsystem: "com.fabolus.app", category: "errors")
    static let mostHeld = 50

    /// - Parameter what: fixed words, and counts at most: it is shared with the diagnostics. Never a glucose value, a dose, a
    ///   name or an identifier.
    /// - Parameter error: only its kind and number are kept. What it says of itself may name a file, an account or a site, so
    ///   it goes no further than iOS's log, and is hidden there.
    public static func note(_ what: String, _ error: (any Error)? = nil) {
        let text = error.map { "\(what): \(code(of: $0))" } ?? what
        if let error {
            log.error("\(text, privacy: .public) (\(String(describing: error), privacy: .private))")
        } else {
            log.error("\(text, privacy: .public)")
        }
        let entry = Entry(date: Date(), text: text)
        let deliver = state.withLock { state in
            if state.deliver == nil, state.held.count < mostHeld { state.held.append(entry) }
            return state.deliver
        }
        deliver?(entry)
    }

    /// Hands over what was held, oldest first, and all that comes from now on. `nil` holds them again.
    public static func deliver(to deliver: (@Sendable (Entry) -> Void)?) {
        let held = state.withLock { state in
            state.deliver = deliver
            defer { if deliver != nil { state.held = [] } }
            return deliver == nil ? [] : state.held
        }
        held.forEach { deliver?($0) }
    }

    /// The error's kind and number, such as "NSCocoaErrorDomain 640", with the one beneath it.
    static func code(of error: any Error) -> String {
        let error = error as NSError
        let own = "\(error.domain) \(error.code)"
        guard let under = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return own }
        return "\(own), \(under.domain) \(under.code)"
    }
}
