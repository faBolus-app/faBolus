import AppIntents
import Foundation
import HueLights

/// The faBolus Focus filter: a Focus (Sleep, say) whose filter has "Hue night lights" on puts the lights in
/// night mode while it is on. iOS runs `perform` in the app's process when the Focus turns on, and again with
/// the default (off) when it turns off.
struct HueNightFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Hue night lights"
    static let description: IntentDescription? = IntentDescription(
        "While this Focus is on, faBolus's Hue lights use night mode, if Night during a Focus is on in faBolus.")

    @Parameter(title: "Hue night lights", default: false)
    var nightLights: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: nightLights ? "Hue night lights on" : "Hue night lights off")
    }

    func perform() async throws -> some IntentResult {
        let value = nightLights
        await MainActor.run {
            HueStore(defaults: .standard).focusAsksForNight = value
            NotificationCenter.default.post(name: HueFocus.changed, object: nil)
        }
        return .result()
    }
}
