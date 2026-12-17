import Foundation

/// How a management write to the pump ended.
public enum PumpWriteOutcome: Sendable, Hashable {
    /// The pump took it, in an authenticated reply.
    case accepted
    /// The pump refused it, in an authenticated reply.
    case refused
    /// No authenticated answer came: it may or may not have been done.
    case unconfirmed
    /// Nothing was sent: this pump isn't managed that way, the app refused it, or the pump isn't connected.
    case notSent
}
