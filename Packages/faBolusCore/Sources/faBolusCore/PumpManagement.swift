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

/// faBolus set the pump's clock to the phone's local time.
public struct PumpClockChange: Sendable, Hashable, Codable {
    /// How far the pump's clock moved, seconds: positive forward.
    public let movedBySeconds: Int
    /// When, by the phone's clock.
    public let at: Date

    public init(movedBySeconds: Int, at: Date) {
        self.movedBySeconds = movedBySeconds
        self.at = at
    }

    /// The logbook entry's title, and the notice's.
    public static let logbookTitle = "Pump clock set"

    /// Which way and how far, in hours and minutes: "Moved forward 1 h 5 min".
    public var movement: String {
        let minutes = (abs(movedBySeconds) + 30) / 60
        let amount: String
        switch (minutes / 60, minutes % 60) {
        case (0, let m): amount = "\(max(m, 1)) min"
        case (let h, 0): amount = "\(h) h"
        case (let h, let m): amount = "\(h) h \(m) min"
        }
        return "Moved \(movedBySeconds >= 0 ? "forward" : "back") \(amount)"
    }

    /// The notice after the change: what moved and by how much.
    public var notice: String {
        "faBolus set the pump's clock to this phone's time. \(movement)."
    }
}
