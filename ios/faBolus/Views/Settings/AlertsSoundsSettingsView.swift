import Alerts
import PhoneApp
import SwiftUI
import faBolusCore

/// Alerts & sounds, laid out as Tandem's Mobi app lays it out: the pump's own alerts, reminders and sounds first,
/// then faBolus's notifications on this phone, then the bedtime check.
struct AlertsSoundsSettingsView: View {
    @Bindable var model: AppModel
    /// The stored policy, read each time the screen shows so the rows follow what a screen under it changed.
    @State private var policy: AlertPolicy?

    init(model: AppModel) {
        self.model = model
    }

    private var ceiling: AlertEscalation { model.alertEscalationCeiling }
    private var permission: NotificationPermission { model.alertSnapshot?.permission ?? .notDetermined }

    var body: some View {
        Form {
            if let banner = model.alertSnapshot?.banners.first(where: { $0 == .notificationsOff }) {
                NotificationsOffSection(banner: banner)
            }
            pumpSection
            Section {
                NavigationLink {
                    NotificationSettingsView(model: model)
                } label: {
                    LabeledContent("Notifications") {
                        HStack {
                            if warnsOfAlarms {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                            Text(policy.map { $0.allAlertsOff ? "Off" : "On" } ?? "")
                        }
                    }
                }
                NavigationLink {
                    QuietModeSettingsView(model: model)
                } label: {
                    LabeledContent("Quiet mode", value: quietText)
                }
                if ceiling > .none {
                    NavigationLink {
                        AlertRepeatSettingsView(model: model)
                    } label: {
                        LabeledContent(
                            AlertRepeatSettingsView.title(ceiling),
                            value: policy.map { repeatIntervalText($0.repeatInterval) } ?? "")
                    }
                }
                NavigationLink {
                    MissedMealSettingsView(model: model)
                } label: {
                    LabeledContent(
                        NotificationBroker.Category.missedMeal.label,
                        value: policy.map { $0.isOn(.missedMeal) ? "On" : "Off" } ?? "")
                }
                NavigationLink {
                    BedtimeCheckSettingsView(model: model)
                } label: {
                    LabeledContent("Bedtime check", value: model.settings.bedtimeCheck.isOn ? "On" : "Off")
                }
            } header: {
                Text("faBolus notifications")
            } footer: {
                Text("A bolus’s result always comes and always alerts, even with faBolus alerts off or quiet.")
            }
        }
        .navigationTitle("Alerts & sounds")
        .onAppear { Task { policy = await model.alertPolicy() } }
    }

    /// The pump's own alerts: the editors for a pump that takes them from the phone, otherwise what a pump with no
    /// screen last reported, read-only.
    @ViewBuilder private var pumpSection: some View {
        if model.offersPumpAlerts {
            Section {
                NavigationLink("Pump alerts & reminders") { PumpAlertsView(model: model) }
                NavigationLink(PumpSoundsCopy.title) { PumpSoundsView(model: model) }
                NavigationLink("CGM alerts") { PumpCGMAlertsView(model: model) }
            } header: {
                Text("Pump")
            } footer: {
                Text("Saved on the pump itself, apart from faBolus’s notifications on this phone.")
            }
        } else if model.showsPumpStateCard {
            let display = model.pumpDisplay(now: model.now)
            Section {
                LabeledContent("Low insulin alert", value: display.lowInsulinAlert ?? PumpDisplay.unknown)
                LabeledContent("Auto-Off", value: display.autoOff ?? PumpDisplay.unknown)
                if let snooze = display.alertSnooze { LabeledContent("Alert snooze", value: snooze) }
            } header: {
                Text("Pump")
            } footer: {
                Text("As the pump last reported them. faBolus doesn’t change them.")
            }
        }
    }

    /// The permissions screen's warning that an alarm has nothing to sound through silent mode, shown here too.
    private var warnsOfAlarms: Bool {
        guard let policy else { return false }
        return AlarmWarning(permission: permission, policy: policy, ceiling: ceiling) != nil
    }

    private var quietText: String {
        if model.settings.quietNow { return "On" }
        return model.settings.quietFollowsFocus ? "During a Focus" : "Off"
    }
}

/// iOS has faBolus's notifications off, with the way to turn them back on.
struct NotificationsOffSection: View {
    let banner: InAppBanner

    var body: some View {
        Section {
            Text(banner.body())
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        } header: {
            Text(banner.title)
        }
    }
}
