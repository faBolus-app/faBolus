import AppIntents
import Foundation
import PhoneApp

/// The faBolus Focus filter. A Focus (Sleep, say) whose filter has "Hue night lights" on puts the lights in
/// night mode while it is on, one with "Bedtime check" on starts the bedtime check as it turns on, one
/// with "Quiet faBolus alerts" on puts faBolus's notifications in quiet mode while it is on, and one with
/// "Control-IQ Sleep" or "Control-IQ Exercise" on starts that activity on a pump switched from the phone and
/// stops it as the Focus ends (`ControlIQFocusPlanner`). iOS runs `perform` in the app's process when the Focus
/// turns on, and again with the defaults (off) when it turns off. A filter's switches can't depend on the paired
/// pump, so the Control-IQ ones show for every pump and do nothing for one with its own screen, nor until the
/// user turns on following a Focus in faBolus.
struct NightFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "faBolus at night"
    static let description: IntentDescription? = IntentDescription(
        """
        While this Focus is on, faBolus's Hue lights use night mode (if Night during a Focus is on in \
        faBolus), and as it turns on faBolus checks the pump for anything likely to alert overnight (if a \
        Focus starts the bedtime check in faBolus), and faBolus's notifications come silently except the ones \
        you let alert while quiet in faBolus. On a pump with no screen of its own, faBolus can also start \
        Control-IQ Sleep or Exercise as this Focus turns on, and stop it as the Focus ends if faBolus started it \
        (if Focus and Shortcuts is on in faBolus's Actions). Turn on one of the two: with both on, faBolus starts \
        neither and tells you.
        """)

    @Parameter(title: "Hue night lights", default: false)
    var nightLights: Bool

    @Parameter(title: "Bedtime check", default: false)
    var bedtimeCheck: Bool

    @Parameter(title: "Quiet faBolus alerts", default: false)
    var quietAlerts: Bool

    @Parameter(title: "Control-IQ Sleep", default: false)
    var controlIQSleep: Bool

    @Parameter(title: "Control-IQ Exercise", default: false)
    var controlIQExercise: Bool

    var displayRepresentation: DisplayRepresentation {
        let parts = [
            nightLights ? "Hue night lights" : nil, bedtimeCheck ? "bedtime check" : nil, quietAlerts ? "quiet" : nil,
            controlIQSleep ? "Control-IQ Sleep" : nil, controlIQExercise ? "Control-IQ Exercise" : nil
        ].compactMap { $0 }
        return DisplayRepresentation(title: "\(parts.isEmpty ? "Off" : parts.joined(separator: ", "))")
    }

    func perform() async throws -> some IntentResult {
        await Self.save(
            NightFocus(
                hueNight: nightLights, bedtimeCheck: bedtimeCheck, quietAlerts: quietAlerts,
                controlIQSleep: controlIQSleep, controlIQExercise: controlIQExercise))
        return .result()
    }

    /// Reads the filter iOS has applied now, in case a change reached no `perform` (the app wasn't running
    /// when the Focus ended). Run by the model (`AppModel.readFocusFilter`) at launch, so a relaunch in the
    /// background doesn't act on a Focus that ended while no process ran, when the app becomes active, and before
    /// a Control-IQ start that waited long. False when iOS gave no answer.
    @discardableResult static func resync() async -> Bool {
        guard let current = try? await current else { return false }
        await save(
            NightFocus(
                hueNight: current.nightLights, bedtimeCheck: current.bedtimeCheck, quietAlerts: current.quietAlerts,
                controlIQSleep: current.controlIQSleep, controlIQExercise: current.controlIQExercise))
        return true
    }

    /// Not before the app's state is built (the phone's first unlock): the settings can't be read then, and
    /// `resync` saves the filter iOS has applied once the app is active.
    @MainActor private static func save(_ focus: NightFocus) {
        guard IntentHost.model != nil else { return }
        focus.save(.standard)
    }
}
