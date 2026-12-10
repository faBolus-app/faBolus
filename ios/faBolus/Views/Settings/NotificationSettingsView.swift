import Alerts
import PhoneApp
import SwiftUI
import faBolusCore

/// One switch per kind of notification, all on by default but the missed-meal advice. "Pump disconnected" is a
/// delay instead, and the bolus result can't be turned off.
struct NotificationSettingsView: View {
    @Bindable var model: AppModel
    @State private var policy: AlertPolicy
    @State private var loaded = false

    /// `policy` is what shows until the model's is read: the stored one replaces it at once.
    init(model: AppModel, policy: AlertPolicy = AlertPolicy()) {
        self.model = model
        _policy = State(initialValue: policy)
    }

    var body: some View {
        Form {
            if let banner = model.alertSnapshot?.banners.first(where: { $0 == .notificationsOff }) {
                Section {
                    Text(banner.body)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                } header: {
                    Text(banner.title)
                }
            }
            Section {
                Picker("Pump disconnected", selection: delay) {
                    ForEach(AlertPolicy.PumpDisconnectDelay.allCases, id: \.self) { Text(label($0)).tag($0) }
                }
                ForEach(
                    AlertPolicy.switchableCategories.filter { $0 != .pumpDisconnect && $0 != .missedMeal }, id: \.self
                ) { category in
                    Toggle(category.label, isOn: binding(category))
                }
            } footer: {
                Text(
                    "“Pump disconnected” waits this long for the pump to come back before it notifies, then reminds you 15 and 30 minutes after the drop."
                )
            }
            missedMealSection
            Section {
                LabeledContent("Bolus result", value: "Always on")
            } footer: {
                Text(
                    "A bolus's result, and the notice when its outcome is unknown, can't be turned off. Bolus results, pump disconnected, connection unstable, the backup urgent low and the bedtime check can break through Focus when iOS allows it."
                )
            }
            Section {
                Toggle("Quiet now", isOn: quietNow)
                Toggle("Quiet during a Focus", isOn: quietFollowsFocus)
            } header: {
                Text("Quiet mode")
            } footer: {
                Text(
                    "While quiet, faBolus’s notifications come silently to Notification Center, and the watch doesn’t vibrate, except the kinds you let alert below. For a Focus, add faBolus’s filter to it in iOS Settings → Focus and turn on Quiet faBolus alerts. Then you can allow faBolus in that Focus and get only what you chose."
                )
            }
            Section {
                LabeledContent("Bolus result", value: "Always alerts")
                ForEach(AlertPolicy.switchableCategories, id: \.self) { category in
                    Toggle(category.label, isOn: whileQuiet(category))
                        .disabled(!model.sends(category, policy: policy))
                }
            } header: {
                Text("Alert while quiet")
            } footer: {
                Text(
                    "Only the bedtime check by default. A kind turned off above, or the bedtime check with nothing set to start it, is greyed out. A notification already showing keeps how it came when quiet mode turns on or off."
                )
            }
        }
        .navigationTitle("Notifications")
        .task {
            policy = await model.alertPolicy()
            loaded = true
        }
    }

    /// Advice, apart from the safety alerts: off until turned on, with its own pre-fill switch and what the
    /// check is doing.
    @ViewBuilder private var missedMealSection: some View {
        Section {
            Toggle(NotificationBroker.Category.missedMeal.label, isOn: binding(.missedMeal))
            if policy.isOn(.missedMeal) {
                Toggle("Fill in the estimate", isOn: prefill)
                LabeledContent("Status", value: model.missedMealState.text)
                if model.missedMealState.offersRetry {
                    Button("Try reading the profile again") { Task { await model.retryMissedMealProfile() } }
                }
            }
        } header: {
            Text("Meals")
        } footer: {
            Text(
                "Loop’s missed meal alert: it notifies when your glucose rises as if you ate without a bolus. Bolus opens the bolus screen, empty unless “Fill in the estimate” is on; Dismiss sets it aside. Answering on the phone or the watch clears it on both, and so does a bolus you give. It never doses."
            )
        }
    }

    private var prefill: Binding<Bool> {
        Binding(get: { model.settings.missedMealPrefill }, set: { model.settings.missedMealPrefill = $0 })
    }

    private var delay: Binding<AlertPolicy.PumpDisconnectDelay> {
        Binding(
            get: { policy.pumpDisconnectDelay },
            set: {
                policy.pumpDisconnectDelay = $0
                save()
            })
    }

    private func binding(_ category: NotificationBroker.Category) -> Binding<Bool> {
        Binding(
            get: { policy.isOn(category) },
            set: {
                policy.setOn($0, for: category)
                save()
            })
    }

    private var quietNow: Binding<Bool> {
        Binding(get: { model.settings.quietNow }, set: { model.settings.quietNow = $0 })
    }

    private var quietFollowsFocus: Binding<Bool> {
        Binding(get: { model.settings.quietFollowsFocus }, set: { model.settings.quietFollowsFocus = $0 })
    }

    private func whileQuiet(_ category: NotificationBroker.Category) -> Binding<Bool> {
        Binding(
            get: { policy.alertsWhileQuiet(category) },
            set: {
                policy.setAlertsWhileQuiet($0, for: category)
                save()
            })
    }

    private func save() {
        guard loaded else { return }
        let policy = policy
        Task { await model.setAlertPolicy(policy) }
    }

    private func label(_ delay: AlertPolicy.PumpDisconnectDelay) -> String {
        switch delay {
        case .immediately: return "Immediately"
        case .oneMinute: return "After 1 min"
        case .fiveMinutes: return "After 5 min"
        case .tenMinutes: return "After 10 min"
        case .fifteenMinutes: return "After 15 min"
        case .thirtyMinutes: return "After 30 min"
        case .never: return "Never"
        }
    }
}
