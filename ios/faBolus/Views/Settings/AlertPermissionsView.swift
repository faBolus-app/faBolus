import Alerts
import PhoneApp
import SwiftUI
import faBolusCore

/// What iOS lets faBolus do to reach you: notifications, Time Sensitive, Critical Alerts and alarms, with a
/// warning when an alarm has nothing that sounds through silent mode, and where to turn each on.
struct AlertPermissionsView: View {
    @Bindable var model: AppModel
    /// Shown instead of what iOS reports, and the ceiling instead of the pump's: for the snapshot tests.
    private let permissionOverride: NotificationPermission?
    private let ceilingOverride: AlertEscalation?
    @State private var policy: AlertPolicy

    static let guide = URL(string: "https://fabolus.org/operate/alerts/#permissions")!

    init(
        model: AppModel, policy: AlertPolicy = AlertPolicy(), permission: NotificationPermission? = nil,
        ceiling: AlertEscalation? = nil
    ) {
        self.model = model
        _policy = State(initialValue: policy)
        permissionOverride = permission
        ceilingOverride = ceiling
    }

    private var permission: NotificationPermission {
        permissionOverride ?? model.alertSnapshot?.permission ?? .notDetermined
    }
    private var ceiling: AlertEscalation { ceilingOverride ?? model.alertEscalationCeiling }

    var body: some View {
        Form {
            if let warning = AlarmWarning(permission: permission, policy: policy, ceiling: ceiling) {
                Section {
                    Label(warning.text, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section {
                LabeledContent("Notifications", value: notificationsText)
                LabeledContent("Time Sensitive", value: settingText(permission.timeSensitive))
                Button("Open faBolus in iOS Settings") { open(UIApplication.openNotificationSettingsURLString) }
            } header: {
                Text("Notifications")
            } footer: {
                Text("Time Sensitive lets the bolus result, a pump disconnect and the urgent low through a Focus.")
            }
            Section {
                LabeledContent("Critical Alerts", value: settingText(permission.criticalAlerts))
                LabeledContent("Alarms", value: alarmsText)
                if permission.alarms == .notDetermined {
                    Button("Allow alarms") { Task { await model.requestAlarmPermission() } }
                }
                LabeledContent("Sound in the app", value: permission.inAppSound ? "Available" : "Not available")
            } header: {
                Text("Alarms through silent mode")
            } footer: {
                Text(alarmsFooter)
            }
            Section {
                Link("How to turn these on", destination: Self.guide)
            }
        }
        .navigationTitle("Permissions")
        .task {
            guard permissionOverride == nil else { return }
            policy = await model.alertPolicy()
        }
    }

    private var alarmsFooter: String {
        let order =
            "An alarm uses the first of these iOS allows and you left on: a Critical Alert, then an iOS alarm, then a sound the app plays while iOS lets it run. Critical Alerts need Apple’s permission for the build, which faBolus doesn’t have yet."
        return ceiling > .none
            ? order : order + " Your pump sounds its own alarms, so faBolus doesn’t use these for it."
    }

    private var notificationsText: String {
        switch permission.authorization {
        case .notDetermined: return "Not asked yet"
        case .denied: return "Off"
        case .provisional, .ephemeral: return "Delivered quietly"
        case .authorized: return permission.alerts == .disabled ? "Off" : "On"
        }
    }

    private var alarmsText: String {
        switch permission.alarms {
        case .unavailable: return "Needs iOS 26"
        case .notDetermined: return "Not asked yet"
        case .denied: return "Off"
        case .authorized: return "On"
        }
    }

    private func settingText(_ setting: NotificationPermission.Setting) -> String {
        switch setting {
        case .enabled: return "On"
        case .disabled: return "Off"
        case .notSupported: return "Not available in this build"
        }
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { UIApplication.shared.open(url) }
    }
}

/// What can't reach you when an alarm comes, for a pump whose alarms the phone sounds.
struct AlarmWarning {
    let text: String

    /// Nothing to warn about under a pump that sounds its own alarms, or when an alarm has a channel that
    /// works with the app closed.
    init?(permission: NotificationPermission, policy: AlertPolicy, ceiling: AlertEscalation) {
        guard ceiling == .critical, !policy.allAlertsOff else { return nil }
        switch NotificationBroker.alarmChannel(availability: permission.alarmAvailability, policy: policy) {
        case .criticalAlert?, .alarm?:
            return nil
        case .sound?:
            text =
                "Only the app’s own sound can sound an alarm through silent mode, and only while iOS lets faBolus run. Allow Alarms (or Critical Alerts) so an alarm rings with the app closed."
        case nil:
            text =
                "Nothing can sound an alarm through silent mode or a Focus: an alarm comes only as a notification, repeated until you acknowledge it. Allow Alarms, or turn a sound back on in Notifications."
        }
    }
}
