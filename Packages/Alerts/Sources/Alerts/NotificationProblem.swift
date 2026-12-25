import Foundation
import faBolusCore

/// What iOS keeps faBolus's notifications from doing, named for what is off: a build whose Time Sensitive alone is off
/// still notifies, and saying "Notifications are off" there would send the user to a switch that is on.
public enum NotificationProblem: Sendable, Hashable, CaseIterable {
    /// Not allowed, or their banners and lists all turned off.
    case off
    /// Delivered to Notification Center alone, with no banner or sound.
    case silent
    /// Allowed, but a Focus can hold back the ones that matter most.
    case timeSensitiveOff

    /// The worst one, or nil while nothing is off (`NotificationPermission.isOff`).
    public init?(_ permission: NotificationPermission) {
        guard permission.isOff else { return nil }
        switch permission.authorization {
        case .denied, .notDetermined: self = .off
        case .provisional, .ephemeral: self = .silent
        case .authorized: self = permission.alerts == .disabled ? .off : .timeSensitiveOff
        }
    }

    public var title: String {
        switch self {
        case .off: return "Notifications are off"
        case .silent: return "Notifications are silent"
        case .timeSensitiveOff: return "Time Sensitive is off"
        }
    }

    /// What it means for this pump: one with no screen of its own (`phoneIsDisplay`) shows its alerts only here.
    public func body(phoneIsDisplay: Bool) -> String {
        switch self {
        case .off:
            return "faBolus can't alert you to bolus results, pump disconnects or urgent lows. "
                + (phoneIsDisplay ? "Your pump's alerts show only while faBolus is open. " : "")
                + "Turn on notifications for faBolus in Settings."
        case .silent:
            return "faBolus's alerts arrive with no banner or sound"
                + (phoneIsDisplay ? ", your pump's too. " : ". ")
                + "Turn on banners and sounds for faBolus in Settings."
        case .timeSensitiveOff:
            return "A Focus can hold back bolus results, pump disconnects and urgent lows. "
                + "Turn on Time Sensitive for faBolus in Settings."
        }
    }
}
