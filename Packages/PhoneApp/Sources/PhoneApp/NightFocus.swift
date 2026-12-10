import Foundation

/// What the faBolus Focus filter iOS last applied asks for: the Hue lights' night mode, the bedtime check as
/// the Focus turns on, and faBolus's quiet mode while it is on. iOS runs the filter's intent in the app's
/// process, which saves this and posts `changed`; each feature reads its own part. The Hue part keeps the
/// key it had when the filter was the Hue lights' alone.
public struct NightFocus: Sendable, Hashable {
    public var hueNight: Bool
    public var bedtimeCheck: Bool
    public var quietAlerts: Bool

    public init(hueNight: Bool = false, bedtimeCheck: Bool = false, quietAlerts: Bool = false) {
        self.hueNight = hueNight
        self.bedtimeCheck = bedtimeCheck
        self.quietAlerts = quietAlerts
    }

    /// Posted when the saved filter changes.
    public static let changed = Notification.Name("com.fabolus.app.focusFilterChanged")
    static let hueNightKey = "hue.focusNight"
    static let bedtimeKey = "bedtimeCheck.focusAsksForCheck"
    static let quietKey = "alerts.focusAsksForQuiet"

    /// The filter as last saved.
    public static func saved(_ defaults: UserDefaults) -> NightFocus {
        NightFocus(
            hueNight: defaults.bool(forKey: hueNightKey), bedtimeCheck: defaults.bool(forKey: bedtimeKey),
            quietAlerts: defaults.bool(forKey: quietKey))
    }

    /// Saves the filter, and posts `changed` when it differs from the one saved.
    @MainActor public func save(_ defaults: UserDefaults) {
        guard Self.saved(defaults) != self else { return }
        defaults.set(hueNight, forKey: Self.hueNightKey)
        defaults.set(bedtimeCheck, forKey: Self.bedtimeKey)
        defaults.set(quietAlerts, forKey: Self.quietKey)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}
