// Adapted from Loop's StopCriticalAlertIntent (LoopKit/Loop `66a153d`,
// Loop/Managers/Alerts/CriticalAlertAlarmScheduler.swift), Copyright © LoopKit Authors, MIT License.

import Alerts
import AppIntents

/// What iOS runs in the app when the user stops one of faBolus's alarms (AlarmKit): it acknowledges the
/// alert the alarm was sounding for, so its repeat stops too, not only the ringing. iOS rebuilds the intent
/// from its parameter with no reference to the app's model, so it goes through `AlarmAcknowledgements`,
/// which holds it until the model registers when iOS launched the app to run it.
struct AlarmStopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop faBolus Alarm"
    static let isDiscoverable = false

    @Parameter(title: "Alert") var alertIdentifier: String

    init() {}

    init(alertIdentifier: String) {
        self.alertIdentifier = alertIdentifier
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await AlarmAcknowledgements.shared.acknowledge(alertIdentifier)
        return .result()
    }
}
