import Foundation
import faBolusCore

/// What the faBolus Focus filter iOS last applied asks for: the Hue lights' night mode, the bedtime check as
/// the Focus turns on, faBolus's quiet mode while it is on, and, on a pump set from the phone, Control-IQ's Sleep or
/// Exercise and the pump's own sounds while it is on. iOS runs the filter's intent in the app's process,
/// which saves this and posts `changed`; each feature reads its own part. The Hue part keeps the key it had
/// when the filter was the Hue lights' alone.
public struct NightFocus: Sendable, Hashable {
    public var hueNight: Bool
    public var bedtimeCheck: Bool
    public var quietAlerts: Bool
    public var controlIQSleep: Bool
    public var controlIQExercise: Bool
    public var pumpSounds: PumpSoundsAsk

    public init(
        hueNight: Bool = false, bedtimeCheck: Bool = false, quietAlerts: Bool = false, controlIQSleep: Bool = false,
        controlIQExercise: Bool = false, pumpSounds: PumpSoundsAsk = PumpSoundsAsk()
    ) {
        self.hueNight = hueNight
        self.bedtimeCheck = bedtimeCheck
        self.quietAlerts = quietAlerts
        self.controlIQSleep = controlIQSleep
        self.controlIQExercise = controlIQExercise
        self.pumpSounds = pumpSounds
    }

    /// Posted when the saved filter changes.
    public static let changed = Notification.Name("com.fabolus.app.focusFilterChanged")
    /// Posted each time iOS tells this process the filter, changed or not. A Control-IQ start goes only within a
    /// few minutes of it: a start saved by an earlier process, or one that waited long for the pump, may be for a
    /// Focus that has ended since.
    public static let read = Notification.Name("com.fabolus.app.focusFilterRead")
    static let hueNightKey = "hue.focusNight"
    static let bedtimeKey = "bedtimeCheck.focusAsksForCheck"
    static let quietKey = "alerts.focusAsksForQuiet"
    static let controlIQSleepKey = "controlIQ.focusAsksForSleep"
    static let controlIQExerciseKey = "controlIQ.focusAsksForExercise"
    static let pumpSoundsKey = "pumpSounds.focusAsks"

    /// The filter as last saved.
    public static func saved(_ defaults: UserDefaults) -> NightFocus {
        NightFocus(
            hueNight: defaults.bool(forKey: hueNightKey), bedtimeCheck: defaults.bool(forKey: bedtimeKey),
            quietAlerts: defaults.bool(forKey: quietKey), controlIQSleep: defaults.bool(forKey: controlIQSleepKey),
            controlIQExercise: defaults.bool(forKey: controlIQExerciseKey),
            pumpSounds: defaults.data(forKey: pumpSoundsKey).flatMap {
                try? JSONDecoder().decode(PumpSoundsAsk.self, from: $0)
            } ?? PumpSoundsAsk())
    }

    /// Saves the filter iOS has applied, posting `changed` when it differs from the one saved, then `read`.
    @MainActor public func save(_ defaults: UserDefaults) {
        if Self.saved(defaults) != self {
            defaults.set(hueNight, forKey: Self.hueNightKey)
            defaults.set(bedtimeCheck, forKey: Self.bedtimeKey)
            defaults.set(quietAlerts, forKey: Self.quietKey)
            defaults.set(controlIQSleep, forKey: Self.controlIQSleepKey)
            defaults.set(controlIQExercise, forKey: Self.controlIQExerciseKey)
            defaults.set(try? JSONEncoder().encode(pumpSounds), forKey: Self.pumpSoundsKey)
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
        NotificationCenter.default.post(name: Self.read, object: nil)
    }
}
