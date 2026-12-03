#if DEBUG
import AppIntents
import Foundation
import WidgetContent
import os

// A debug-only experiment: the Live Activity's probe buttons (A, B, D, E), one kind of App Intent each, to find
// which kind iOS runs in the app's process without holding the tap for 3 seconds afterwards. Each only
// logs where it ran and, in the app, counts the tap (`LiveActivityProbes`). None reaches the pump, the
// ledger, the dose composer, the alerts or the settings.

private let probeLog = Logger(subsystem: "com.fabolus.app", category: "probe")

/// Logs the probe's line, then hands it to the app when this process is the app.
private func runProbe(_ index: Int) async {
    let process = ProcessInfo.processInfo
    let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
    let inApp = await LiveActivityProbes.inApp
    let letter = LiveActivityProbes.letters[index]
    probeLog.notice(
        "probe \(letter, privacy: .public) perform process=\(process.processName, privacy: .public) pid=\(process.processIdentifier, privacy: .public) inApp=\(inApp, privacy: .public) at=\(stamp, privacy: .public)"
    )
    await LiveActivityProbes.run(index)
}

/// A: the kind the Live Activity's real buttons use, with "runs while locked" stated rather than left to
/// the default: what the real Stop intent would become.
struct ProbeAIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Probe A" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    func perform() async throws -> some IntentResult {
        await runProbe(0)
        return .result()
    }
}

/// B: a plain intent that runs in the background and may come to the foreground, allowed while locked.
struct ProbeBIntent: AppIntent {
    static var title: LocalizedStringResource { "Probe B" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    func perform() async throws -> some IntentResult {
        await runProbe(1)
        return .result()
    }
}

/// D: an audio-playback intent, which iOS also runs in the app's process, allowed while locked.
struct ProbeDIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Probe D" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    func perform() async throws -> some IntentResult {
        await runProbe(2)
        return .result()
    }
}

/// E: B that needs Face ID or the passcode: the control that must ask on a locked phone.
struct ProbeEIntent: AppIntent {
    static var title: LocalizedStringResource { "Probe E" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    func perform() async throws -> some IntentResult {
        await runProbe(3)
        return .result()
    }
}
#endif
