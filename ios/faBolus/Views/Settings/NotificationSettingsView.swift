import Alerts
import PhoneApp
import SwiftUI
import faBolusCore

/// A switch for all of faBolus's alerts but the bolus result, then one per kind of notification, all on by
/// default but the missed-meal advice. "Pump disconnected" is a delay instead, and the bolus result has no
/// switch at all. For a pump whose alarms the phone sounds, how far each kind repeats, how often, and which
/// sounds an alarm may use.
struct NotificationSettingsView: View {
    @Bindable var model: AppModel
    @State private var policy: AlertPolicy
    @State private var loaded = false
    /// The ceiling shown instead of the pump's: for the snapshot tests, since no pump raises it yet.
    private let ceilingOverride: AlertEscalation?

    /// `policy` is what shows until the model's is read: the stored one replaces it at once.
    init(model: AppModel, policy: AlertPolicy = AlertPolicy(), ceiling: AlertEscalation? = nil) {
        self.model = model
        _policy = State(initialValue: policy)
        ceilingOverride = ceiling
    }

    private var ceiling: AlertEscalation { ceilingOverride ?? model.alertEscalationCeiling }
    private var permission: NotificationPermission { model.alertSnapshot?.permission ?? .notDetermined }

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
                Toggle("faBolus alerts", isOn: alertsOn)
                NavigationLink {
                    AlertPermissionsView(model: model, policy: policy, ceiling: ceilingOverride)
                } label: {
                    LabeledContent("Permissions") {
                        if AlarmWarning(permission: permission, policy: policy, ceiling: ceiling) != nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                }
            } footer: {
                Text(
                    policy.allAlertsOff
                        ? "faBolus sounds no alarm and sends no notification, not even for a pump alarm or an urgent low, except a bolus’s result: delivered, stopped early, or that it may not have been delivered. The app still shows the pump’s status and alerts, and an unknown bolus outcome still blocks the next bolus until it’s settled; the watch shows only bolus results."
                        : "Turn off if another app (Dexcom’s, Tandem’s) already alerts you and you don’t want each alert twice. A bolus’s result still comes: no other app can tell you how your bolus ended."
                )
            }
            kindsSections.disabled(policy.allAlertsOff)
            // Not greyed with all alerts off: the bolus result still repeats, at the interval chosen here.
            if ceiling > .none { repeatSection }
            if ceiling == .critical { soundsSection.disabled(policy.allAlertsOff) }
        }
        .navigationTitle("Notifications")
        .task {
            policy = await model.alertPolicy()
            loaded = true
        }
    }

    @ViewBuilder private var kindsSections: some View {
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
                "A bolus’s result, and the notice when its outcome is unknown, can’t be turned off, even with all of faBolus’s alerts. Bolus results, pump disconnected, connection unstable, the backup urgent low and the bedtime check can break through Focus when iOS allows it."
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

    /// How far each kind that can repeat may go, up to what the pump allows.
    @ViewBuilder private var repeatSection: some View {
        Section {
            ForEach(NotificationBroker.Category.allCases.filter(\.canEscalate), id: \.self) { category in
                Picker(category.label, selection: limit(category)) {
                    ForEach(AlertEscalation.allCases.filter { $0 <= reach(category) }, id: \.self) {
                        Text(label($0)).tag($0)
                    }
                }
                // With all alerts off only the bolus result still comes, so only its row stays live.
                .disabled(!policy.notifies(category))
            }
            Picker("Repeat every", selection: interval) {
                ForEach(AlertPolicy.RepeatInterval.allCases, id: \.self) { Text(label($0)).tag($0) }
            }
        } header: {
            Text("Repeat until acknowledged")
        } footer: {
            Text(repeatFooter)
        }
    }

    /// Which sounds an alarm may use, strongest first.
    @ViewBuilder private var soundsSection: some View {
        Section {
            ForEach(AlarmChannel.allCases, id: \.self) { channel in
                Toggle(isOn: channelOn(channel)) {
                    VStack(alignment: .leading) {
                        Text(channel.label)
                        Text(permission.alarmAvailability.allows(channel) ? "Allowed by iOS" : "Not allowed by iOS")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Alarm sounds")
        } footer: {
            Text(
                "An alarm uses the first one iOS allows that’s on here. Turn one off and it uses the next; turn them all off and alarms come only as repeated notifications, which silent mode and a Focus can hold."
            )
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

    private var alertsOn: Binding<Bool> {
        Binding(
            get: { !policy.allAlertsOff },
            set: {
                policy.allAlertsOff = !$0
                save()
            })
    }

    /// The furthest `category` can go under this pump: its own most, capped at the ceiling.
    private func reach(_ category: NotificationBroker.Category) -> AlertEscalation {
        min(category.maxEscalation, ceiling)
    }

    private func limit(_ category: NotificationBroker.Category) -> Binding<AlertEscalation> {
        Binding(
            get: { min(policy.escalationLimit(for: category), reach(category)) },
            set: {
                // The highest choice is "as far as it asks", so a ceiling raised later reaches it.
                policy.setEscalationLimit($0 == reach(category) ? .critical : $0, for: category)
                save()
            })
    }

    private func channelOn(_ channel: AlarmChannel) -> Binding<Bool> {
        Binding(
            get: { policy.isChannelOn(channel) },
            set: {
                policy.setChannel(channel, on: $0)
                save()
            })
    }

    private func label(_ escalation: AlertEscalation) -> String {
        switch escalation {
        case .none: return "Once"
        case .repeat: return "Repeat"
        case .critical: return "Alarm"
        }
    }

    private var repeatFooter: String {
        let base =
            "Your pump has no screen to sound its alarms, so faBolus repeats them at the interval you choose until you tap or swipe the notification, stop the alarm, or acknowledge it in the app. An alert already repeating keeps its interval until it’s acknowledged. Alarm also sounds through silent mode: pump alarms, malfunctions and the urgent low. Pump and CGM alerts and an unknown bolus outcome repeat; reminders come once. Once comes once, like any notification."
        guard policy.repeatInterval == .never else { return base }
        return base
            + "\n\nWith Don’t repeat, each alert comes once and an alarm rings once until you stop it. An alarm or alert you miss, or don’t acknowledge, doesn’t come back, and your pump has no screen to show it. A bolus whose outcome is unknown still repeats, every 5 minutes, until it’s settled or cleared; set Bolus result to Once to stop that too."
    }

    private var interval: Binding<AlertPolicy.RepeatInterval> {
        Binding(
            get: { policy.repeatInterval },
            set: {
                policy.repeatInterval = $0
                save()
            })
    }

    private func label(_ interval: AlertPolicy.RepeatInterval) -> String {
        switch interval {
        case .twoMinutes: return "2 min"
        case .fiveMinutes: return "5 min"
        case .tenMinutes: return "10 min"
        case .thirtyMinutes: return "30 min"
        case .never: return "Don’t repeat"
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
