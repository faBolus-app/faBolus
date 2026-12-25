import Alerts
import PhoneApp
import SwiftUI
import faBolusDesign

/// A pump alarm shown full screen while the app is in front, on a pump with no screen of its own, until the user
/// acknowledges it here. The notification, its repeat and the alarm's sound come from the alert pipeline as they
/// would without it. Acknowledge stops them and sends the pump its dismissal, as the Alerts tab's Dismiss does
/// (`AppModel.acknowledgeAlarmScreen`); an alarm the pump keeps stays in the Alerts tab.
struct AlarmScreen: View {
    let alarm: FullScreenAlarm
    /// When the pump last reported it, while faBolus can't say it still does.
    var lastReport: AlarmLastReport?
    let acknowledge: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 56))
                    .foregroundStyle(AppTheme.low).accessibilityHidden(true)
                Text("Pump alarm").font(.headline).foregroundStyle(.secondary)
                Text(alarm.title).font(.largeTitle).bold().multilineTextAlignment(.center)
                if !alarm.body.isEmpty {
                    Text(alarm.body).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let lastReport { Text(Self.words(lastReport)).multilineTextAlignment(.center) }
                Button(action: acknowledge) {
                    Text("Acknowledge").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Text(
                    "This stops faBolus repeating the alarm and asks the pump to clear it. If the pump still reports "
                        + "it, it stays in the Alerts tab."
                )
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(24)
            .padding(.top, 40)
        }
        .interactiveDismissDisabled()
    }

    private static func words(_ lastReport: AlarmLastReport) -> String {
        switch lastReport {
        case .at(let date):
            let today = Calendar.current.isDateInToday(date)
            let when = date.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
            return "Last reported \(today ? "at " : "")\(when). faBolus isn't connected to the pump now."
        case .beforeLaunch:
            return "This is from before faBolus last closed. It hasn't read the pump's alarms since."
        }
    }
}
