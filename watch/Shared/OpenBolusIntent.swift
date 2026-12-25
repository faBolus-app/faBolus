import AppIntents

/// Opens the watch app at the bolus entry, for its control. Compiled into the app and its widget extension: the extension
/// draws the control, and the app opens to run this. It enters and sends nothing.
struct OpenBolusIntent: AppIntent {
    static var title: LocalizedStringResource { "Bolus with faBolus" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { true }

    @MainActor
    func perform() async throws -> some IntentResult {
        OpenBolus.askedAt = Date()
        return .result()
    }
}

/// Left for the app, which may still be starting.
@MainActor
enum OpenBolus {
    static var askedAt: Date?
}
