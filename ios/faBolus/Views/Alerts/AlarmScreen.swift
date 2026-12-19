import Alerts
import SwiftUI
import faBolusDesign

/// A pump alarm shown full screen while the app is in front, on a pump with no screen of its own, until the user
/// acknowledges it here. It only shows the alarm: the notification, its repeat and the alarm's sound come from the
/// alert pipeline as they would without it, and Acknowledge sends nothing to the pump, whose alarm is dismissed from
/// the Alerts tab or the notification.
struct AlarmScreen: View {
    let alarm: FullScreenAlarm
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
                Button(action: acknowledge) {
                    Text("Acknowledge").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Text(
                    "This stops faBolus repeating the alarm. It stays in the Alerts tab, where you can clear it on "
                        + "the pump, for as long as the pump reports it."
                )
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(24)
            .padding(.top, 40)
        }
        .interactiveDismissDisabled()
    }
}
