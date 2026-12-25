import AppIntents
import StatusContent

/// The tap on one of faBolus's controls (`StatusControl`). Compiled into the app and the widget extension: the extension draws
/// the control, and iOS runs this in the app's process, launching it in the background if need be, because it is a
/// `LiveActivityIntent`. It never opens the app: an Apple Watch leaves out a control that would.
struct SetStatusControlIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource { "Set a faBolus control" }
    static var isDiscoverable: Bool { false }
    // Runs on a locked iPhone, as the same Shortcuts actions do: a tap on the watch finds the phone in a pocket.
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @Parameter(title: "Control") var control: String
    @Parameter(title: "On") var value: Bool

    init() {}

    init(_ control: StatusControl) { self.control = control.rawValue }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await StatusControlActions.run(control, on: value)
        return .result()
    }
}

extension StatusControlActions.Failure: @retroactive CustomLocalizedStringResourceConvertible {
    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: return "faBolus isn't ready yet. Try again."
        case .refused(let why): return "\(why)"
        }
    }
}
