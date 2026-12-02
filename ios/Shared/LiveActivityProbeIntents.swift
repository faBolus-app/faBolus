#if DEBUG
import AppIntents
import Foundation
import WidgetContent
import os

// A debug-only experiment: the Live Activity's probe buttons A–E, one kind of App Intent each, to find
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

/// A: today's baseline, the kind the Live Activity's real buttons use.
struct ProbeAIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Probe A" }
    static var isDiscoverable: Bool { false }

    func perform() async throws -> some IntentResult {
        await runProbe(0)
        return .result()
    }
}

/// B: a plain intent that runs in the background and may come to the foreground.
struct ProbeBIntent: AppIntent {
    static var title: LocalizedStringResource { "Probe B" }
    static var isDiscoverable: Bool { false }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    func perform() async throws -> some IntentResult {
        await runProbe(1)
        return .result()
    }
}

/// C: a plain intent that runs only in the background.
struct ProbeCIntent: AppIntent {
    static var title: LocalizedStringResource { "Probe C" }
    static var isDiscoverable: Bool { false }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .background }

    func perform() async throws -> some IntentResult {
        await runProbe(2)
        return .result()
    }
}

/// D: an audio-playback intent, which iOS also runs in the app's process.
struct ProbeDIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Probe D" }
    static var isDiscoverable: Bool { false }

    func perform() async throws -> some IntentResult {
        await runProbe(3)
        return .result()
    }
}

/// E: B that needs Face ID or the passcode, to see whether a locked phone asks for them.
struct ProbeEIntent: AppIntent {
    static var title: LocalizedStringResource { "Probe E" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    func perform() async throws -> some IntentResult {
        await runProbe(4)
        return .result()
    }
}
#endif
