import AppIntents
import Foundation
import StatusContent
import os

// The Live Activity's buttons. Compiled into both the app and the widget extension: the extension draws
// the buttons, and iOS runs them in the app's process, where `LiveActivityActions` hands the tap to the
// app's model. Each carries one tap: the action and the screen it was drawn on.
//
// From iOS 26 they are plain App Intents that may come to the foreground, not `LiveActivityIntent`s. iOS
// takes a `LiveActivityIntent` to be one that may start a Live Activity, and holds every tap as running for
// 3 s after `perform()` returns, waiting for one to start. Seen on a device (iOS 26.6): with the background and
// dynamic foreground modes iOS runs the intent in the app's process, launching the app if it isn't running,
// and the tap ends when `perform()` does. With the background mode alone it runs in the widget extension,
// where no handler is set and the tap would do nothing. Nothing here ever asks to come to the foreground.
// Below iOS 26 there are no modes (and `ForegroundContinuableIntent` can't be built into the extension), so
// the buttons there keep the `LiveActivityIntent`s (`PanelButton` picks).

private let intentLog = Logger(subsystem: "com.fabolus.app", category: "LiveActivity")

/// Hands the tap to the app, and logs which process ran it: a tap the extension ran does nothing.
@MainActor
private func runTap(_ tap: String, unlocked: Bool) async {
    let handled = await LiveActivityActions.run(tap, unlocked: unlocked)
    let process = ProcessInfo.processInfo.processName
    intentLog.info("intent ran in \(process, privacy: .public), handled \(handled, privacy: .public)")
}

/// A step that may lead to insulin or changes the pump: 1 → 2 → 3, Go on, and Clear on pump. iOS asks for
/// Face ID or the passcode first on a locked iPhone.
struct LiveActivityActionIntent: AppIntent {
    static var title: LocalizedStringResource { "Live Activity step" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Tap") var tap: String

    init() {}

    init(_ tap: LiveActivityTap) {
        self.tap = tap.encoded
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await runTap(tap, unlocked: true)
        return .result()
    }
}

/// A step that sends no insulin and changes nothing on the pump but stopping a bolus: choosing the dose,
/// Cancel, leaving a screen, the next alert, the chart's span. Cancel is never gated anywhere in the app.
/// Allowed while locked as far as the intent goes, but iOS still asks to unlock for any Live Activity button
/// tapped on a locked Lock Screen (seen on iOS 26.6), then runs it.
struct LiveActivityStopIntent: AppIntent {
    static var title: LocalizedStringResource { "Live Activity stop" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Tap") var tap: String

    init() {}

    init(_ tap: LiveActivityTap) {
        self.tap = tap.encoded
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await runTap(tap, unlocked: false)
        return .result()
    }
}

/// `LiveActivityActionIntent` below iOS 26, as a `LiveActivityIntent`, the kind iOS runs in the app's process
/// there.
struct LegacyLiveActivityActionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Live Activity step (before iOS 26)" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Tap") var tap: String

    init() {}

    init(_ tap: LiveActivityTap) {
        self.tap = tap.encoded
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await runTap(tap, unlocked: true)
        return .result()
    }
}

/// `LiveActivityStopIntent` below iOS 26, as a `LiveActivityIntent`; and Cancel on every version, since a
/// `LiveActivityIntent` is documented to run in the app's process.
struct LegacyLiveActivityStopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Live Activity stop (before iOS 26)" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @Parameter(title: "Tap") var tap: String

    init() {}

    init(_ tap: LiveActivityTap) {
        self.tap = tap.encoded
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await runTap(tap, unlocked: false)
        return .result()
    }
}
