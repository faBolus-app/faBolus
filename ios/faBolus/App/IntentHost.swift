import AppIntents
import PhoneApp

/// Where every App Intent in the app finds the app's model: the Live Activity's shortcuts, the status
/// actions (to know whether faBolus has just started) and any later one. The app delegate sets it at launch,
/// before iOS runs an intent that launched the app.
@MainActor
enum IntentHost {
    static var model: AppModel?

    /// The model, or an error Shortcuts shows when an intent arrives before the app has built it.
    static func requireModel() throws -> AppModel {
        guard let model else { throw IntentError.notReady }
        return model
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady

    var localizedStringResource: LocalizedStringResource { "faBolus isn't ready yet. Try again." }
}
