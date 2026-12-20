import AppIntents
import Foundation
import PhoneApp

/// The faBolus Focus filter. A Focus (Sleep, say) whose filter has "Hue night lights" on puts the lights in
/// night mode while it is on, one with "Bedtime check" on starts the bedtime check as it turns on, and one
/// with "Quiet faBolus alerts" on puts faBolus's notifications in quiet mode while it is on. iOS
/// runs `perform` in the app's process when the Focus turns on, and again with the defaults (off) when it
/// turns off.
struct NightFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "faBolus at night"
    static let description: IntentDescription? = IntentDescription(
        """
        While this Focus is on, faBolus's Hue lights use night mode (if Night during a Focus is on in \
        faBolus), and as it turns on faBolus checks the pump for anything likely to alert overnight (if a \
        Focus starts the bedtime check in faBolus), and faBolus's notifications come silently except the ones \
        you let alert while quiet in faBolus.
        """)

    @Parameter(title: "Hue night lights", default: false)
    var nightLights: Bool

    @Parameter(title: "Bedtime check", default: false)
    var bedtimeCheck: Bool

    @Parameter(title: "Quiet faBolus alerts", default: false)
    var quietAlerts: Bool

    var displayRepresentation: DisplayRepresentation {
        let parts = [
            nightLights ? "Hue night lights" : nil, bedtimeCheck ? "bedtime check" : nil, quietAlerts ? "quiet" : nil
        ].compactMap { $0 }
        return DisplayRepresentation(title: "\(parts.isEmpty ? "Off" : parts.joined(separator: ", "))")
    }

    func perform() async throws -> some IntentResult {
        await Self.save(NightFocus(hueNight: nightLights, bedtimeCheck: bedtimeCheck, quietAlerts: quietAlerts))
        return .result()
    }

    /// Reads the filter iOS has applied now, in case a change reached no `perform` (the app wasn't running
    /// when the Focus ended). Called when the app becomes active.
    static func resync() async {
        guard let current = try? await current else { return }
        await save(
            NightFocus(
                hueNight: current.nightLights, bedtimeCheck: current.bedtimeCheck, quietAlerts: current.quietAlerts))
    }

    /// Not before the app's state is built (the phone's first unlock): the settings can't be read then, and
    /// `resync` saves the filter iOS has applied once the app is active.
    @MainActor private static func save(_ focus: NightFocus) {
        guard IntentHost.model != nil else { return }
        focus.save(.standard)
    }
}
