import AppIntents
import Foundation
import PhoneApp
import faBolusCore

// Shortcuts actions that turn faBolus's quiet mode on and off, for an automation (a time, a place, a calendar event)
// where a Focus doesn't fit. They set what Quiet now in Settings › Alerts sets, through the model, so the switch, Home and
// the alerts agree whichever set it. Neither reaches the pump, which still sounds.

/// How long quiet mode lasts, as the Quiet now sheet offers it.
enum QuietLengthAppEnum: String, AppEnum {
    case wakeTime, oneHour, fourHours, time, untilOff

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Quiet Length" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .wakeTime: "until I wake", .oneHour: "for 1 hour", .fourHours: "for 4 hours", .time: "until a time",
            .untilOff: "until I turn it off"
        ]
    }
}

struct TurnOnQuietIntent: AppIntent {
    static var title: LocalizedStringResource { "Turn On Quiet" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Makes faBolus's alerts arrive silently on this iPhone and the watch, except the ones you let through. The pump \
            still sounds. “Until I wake” is the end of the pump's Sleep schedule, or the bedtime check's wake time.
            """)
    }

    // Runs on a locked iPhone: an automation for a meeting or the night fires with the phone put down.
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    static var openAppWhenRun: Bool { false }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "How Long", default: .wakeTime)
    var length: QuietLengthAppEnum

    @Parameter(title: "Time", kind: .time)
    var time: Date?

    static var parameterSummary: some ParameterSummary {
        // Xcode 26 can't tell the type by itself here.
        When(\TurnOnQuietIntent.$length, .equalTo, .time) {
            Summary("Quiet faBolus \(\.$length) \(\.$time)")
        } otherwise: {
            Summary("Quiet faBolus \(\.$length)")
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = try IntentHost.requireModel()
        let end: Date?
        switch length {
        case .wakeTime:
            // Quiet at once, by what is known. A run that launched the app then gives the pump a few seconds to say when
            // its Sleep schedule ends, which isn't kept between launches.
            model.turnOnQuiet(until: model.quietWakeTime.date)
            for _ in 0..<10 where model.pump.sleepSchedules == nil && model.isAwaitingFirstPumpRead {
                try? await Task.sleep(for: .seconds(1))
            }
            end = model.quietWakeTime.date
        case .oneHour: end = model.now.addingTimeInterval(3600)
        case .fourHours: end = model.now.addingTimeInterval(4 * 3600)
        case .time:
            guard let time else { throw $time.needsValueError("Until when?") }
            end = model.nextTime(of: time)
        case .untilOff: end = nil
        }
        model.turnOnQuiet(until: end)
        let text = end.map { "Quiet until \(quietEndText($0, now: model.now, in: .current))." }
        return .result(dialog: "\(text ?? "Quiet until you turn it off.")")
    }
}

struct TurnOffQuietIntent: AppIntent {
    static var title: LocalizedStringResource { "Turn Off Quiet" }
    static var description: IntentDescription? {
        IntentDescription("Ends faBolus's quiet mode. One a Focus turned on lasts until that Focus ends.")
    }

    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    static var openAppWhenRun: Bool { false }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = try IntentHost.requireModel()
        model.turnOffQuiet()
        return .result(
            dialog: model.isQuiet
                ? "faBolus stays quiet until your Focus ends." : "faBolus’s alerts are back to normal.")
    }
}
