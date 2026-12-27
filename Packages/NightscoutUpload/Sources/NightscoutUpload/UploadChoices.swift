import Foundation

/// What the user lets faBolus send, each from the moment it was turned on. Everything starts off.
public struct UploadChoices: Codable, Hashable, Sendable {
    public enum Choice: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
        case bolusesAndCarbs, basal, glucose, statusAndChanges, profile
        /// The backup CGM's readings where the pump has none. Only with `glucose`.
        case backupGlucose
        case fingersticks
        /// Control-IQ's Exercise and Sleep, when it took over the insulin or let go of it, and its boluses refused.
        case modes
        /// What the pump's calculator had for each bolus. Only with `bolusesAndCarbs`.
        case calculator
        /// The pump's own alarms, alerts and reminders.
        case notices
        /// Its CGM alerts, the glucose ones among them.
        case cgmAlerts
        /// Settings beyond the profile, and the profiles not in use, which go in its record. Only with `profile`.
        case settings
        /// The CGM sensor's state.
        case sensor
        /// A G6 transmitter's ID, which can be enough to connect to it. Only with `sensor`.
        case transmitterID
        /// The iPhone's battery.
        case phone

        /// The choice that adds to this one's records, and is off without it.
        var part: Choice? {
            switch self {
            case .bolusesAndCarbs: .calculator
            case .glucose: .backupGlucose
            case .profile: .settings
            case .sensor: .transmitterID
            default: nil
            }
        }

        /// Those with records in the pump's history.
        static let fromHistory: [Choice] = [
            .bolusesAndCarbs, .basal, .glucose, .backupGlucose, .statusAndChanges, .fingersticks, .modes,
            .calculator, .notices, .cgmAlerts
        ]
    }

    /// When each choice that is on starts from. Nothing older is sent.
    public private(set) var since: [Choice: Date] = [:]

    public init() {}

    public func isOn(_ choice: Choice) -> Bool { since[choice] != nil }

    /// Turns `choice` on from `date`. One already on keeps the time it started from.
    public mutating func turnOn(_ choice: Choice, from date: Date) {
        if since[choice] == nil { since[choice] = date }
    }

    /// What is on of the pump's records, all of it from `date`: for a fill. The backup CGM's readings aren't the pump's.
    func filling(from date: Date) -> UploadChoices {
        var choices = self
        choices.since = since.filter { Choice.fromHistory.contains($0.key) && $0.key != .backupGlucose }
            .mapValues { _ in date }
        return choices
    }

    /// The earliest time anything of the history is wanted from; `nil` when none of it is.
    public var earliest: Date? { Choice.fromHistory.compactMap { since[$0] }.min() }

    public mutating func turnOff(_ choice: Choice) {
        since[choice] = nil
        if let part = choice.part { since[part] = nil }
    }
}
