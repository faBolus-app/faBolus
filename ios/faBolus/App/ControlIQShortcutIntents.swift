import AppIntents
import PhoneApp
import faBolusCore

// Shortcuts actions that start and stop Control-IQ's Exercise and Sleep on a pump switched from the phone, so Siri
// and iOS automations (a time, a place, an Apple Watch workout starting and ending) can run them. They are
// faBolus's first Shortcuts actions that write to the pump. Each goes through the Actions switch's checks, the
// access policy as a tap on this phone does (the read-only switch stops it) and the pump session's signed write,
// sends once or not at all, says what happened and puts it in the logbook, with a notice only when it failed
// (`AppModel.runControlIQShortcut`). None
// reaches the bolus path. A pump with its own screen gets an answer and nothing sent.

enum ControlIQActivityAppEnum: String, AppEnum {
    case exercise, sleep

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Control-IQ Activity" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [.exercise: "Exercise", .sleep: "Sleep"]
    }

    var activity: ControlIQSwitch {
        switch self {
        case .exercise: return .exercise
        case .sleep: return .sleep
        }
    }
}

/// The run both actions share.
@MainActor
enum ControlIQShortcutRunner {
    /// How long a run may wait for the pump: a run that launched faBolus, or one while the link is coming back.
    static let waitSeconds = 20

    static func run(_ activity: ControlIQSwitch, on: Bool) async throws -> ControlIQActivityResult {
        let model = try IntentHost.requireModel()
        for _ in 0..<waitSeconds where model.controlIQShortcutWaits {
            try? await Task.sleep(for: .seconds(1))
        }
        return await model.runControlIQShortcut(activity, on: on)
    }
}

struct StartControlIQActivityIntent: AppIntent {
    static var title: LocalizedStringResource { "Start Control-IQ Activity" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Starts Control-IQ Exercise or Sleep on a pump with no screen of its own, as the switch in faBolus's \
            Actions tab does, and only when that switch could be used. Nothing is kept to send later. Gives True \
            when the pump then reports the activity on; a run that didn't start it posts a notice.
            """)
    }

    // Runs on a locked iPhone (the owner's choice): a workout automation fires with the phone in a pocket, and one
    // held for an unlock would start Exercise after the workout. Neither action has a Siri phrase, so only a
    // shortcut or automation the user made runs them, and only once Focus and Shortcuts is on in faBolus.
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    static var openAppWhenRun: Bool { false }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Activity")
    var activity: ControlIQActivityAppEnum

    static var parameterSummary: some ParameterSummary { Summary("Start \(\.$activity)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let result = try await ControlIQShortcutRunner.run(activity.activity, on: true)
        return .result(value: result.succeeded, dialog: "\(result.message)")
    }
}

struct StopControlIQActivityIntent: AppIntent {
    static var title: LocalizedStringResource { "Stop Control-IQ Activity" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Stops Control-IQ Exercise or Sleep on a pump with no screen of its own, as the switch in faBolus's \
            Actions tab does, whoever started it. Gives True when the pump then reports it off; a run that \
            didn't stop it posts a notice.
            """)
    }

    // As for the start.
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    static var openAppWhenRun: Bool { false }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Activity")
    var activity: ControlIQActivityAppEnum

    static var parameterSummary: some ParameterSummary { Summary("Stop \(\.$activity)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let result = try await ControlIQShortcutRunner.run(activity.activity, on: false)
        return .result(value: result.succeeded, dialog: "\(result.message)")
    }
}
