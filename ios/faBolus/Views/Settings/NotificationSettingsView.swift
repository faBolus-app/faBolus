import Alerts
import PhoneApp
import SwiftUI
import faBolusCore

// Three pages under Settings › Alerts: which kinds still alert while quiet, repeats with the alarm sounds, and the missed
// meal alert. Each reads the stored policy as it opens and saves the whole of it on each change.

/// Which kinds still alert while quiet mode is on, by hand or with a Focus.
struct QuietModeSettingsView: View {
    @Bindable var model: AppModel
    @State private var draft: AlertPolicyDraft

    /// `policy` is what shows until the model's is read: the stored one replaces it at once.
    init(model: AppModel, policy: AlertPolicy = AlertPolicy()) {
        self.model = model
        _draft = State(initialValue: AlertPolicyDraft(policy))
    }

    var body: some View {
        Form {
            Section("From your pump") {
                ForEach(PumpAlertSwitch.Topic.allCases, id: \.self) { topic in
                    Toggle(isOn: whileQuiet(topic)) {
                        Text(topic.title)
                        if let mixed = mixed(topic) { Text(mixed) }
                    }
                    .disabled(!sends(topic))
                }
                row(.pumpAlert)
            }
            Section {
                LabeledContent(NotificationBroker.Category.bolusReconciliation.label, value: "Always alerts")
                ForEach(model.alertSwitches.filter { !Self.fromPump.contains($0) }, id: \.self) { row($0) }
            } header: {
                Text("From faBolus on this iPhone")
            } footer: {
                Text(
                    "While quiet, notifications arrive silently and the watch doesn’t vibrate, except bolus results, "
                        + "alarms and alerts you let through. A greyed-out one is off.")
            }
            Section { PageRow("Quiet during a Focus", .focus, value: onOff(model.settings.quietFollowsFocus)) }
        }
        .navigationTitle("Alerts while quiet")
        .task { await draft.load(model) }
    }

    /// The categories the pump's own rows cover: its glucose and sensor alerts by what they warn of, as on Alerts.
    private static let fromPump: [NotificationBroker.Category] = [.pumpAlert, .pumpCgmAlert]

    private func row(_ category: NotificationBroker.Category) -> some View {
        Toggle(category.label, isOn: whileQuiet(category)).disabled(!model.sends(category, policy: draft.policy))
    }

    private func sends(_ topic: PumpAlertSwitch.Topic) -> Bool {
        model.clearsPumpAlertsHere || (!draft.policy.allAlertsOff && topic.alerts.contains(where: draft.policy.isOn))
    }

    /// Which of a topic's alerts come through when not all do, as from before they had one row.
    private func mixed(_ topic: PumpAlertSwitch.Topic) -> String? {
        let through = topic.alerts.filter(draft.policy.alertsWhileQuiet)
        guard !through.isEmpty, through.count < topic.alerts.count else { return nil }
        return "Now only \(through.map(\.label).formatted(.list(type: .and)))"
    }

    /// On when every alert of the topic comes through.
    private func whileQuiet(_ topic: PumpAlertSwitch.Topic) -> Binding<Bool> {
        Binding(
            get: { topic.alerts.allSatisfy(draft.policy.alertsWhileQuiet) },
            set: { on in
                draft.change(model) { policy in
                    for alert in topic.alerts { policy.setAlertsWhileQuiet(on, for: alert) }
                }
            })
    }

    private func whileQuiet(_ category: NotificationBroker.Category) -> Binding<Bool> {
        Binding(
            get: { draft.policy.alertsWhileQuiet(category) },
            set: { on in draft.change(model) { $0.setAlertsWhileQuiet(on, for: category) } })
    }
}

/// For a pump whose alarms the phone sounds: how far each kind repeats, how often, and which sounds an alarm may
/// use. Offered only when the pump's ceiling is above `.none`; the sounds only at `.critical`.
struct AlertRepeatSettingsView: View {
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

    /// The screen's name, which says alarm sounds only where it has them.
    static func title(_ ceiling: AlertEscalation) -> String {
        ceiling == .critical ? "Repeats & alarms" : "Repeats"
    }

    private var ceiling: AlertEscalation { ceilingOverride ?? model.alertEscalationCeiling }
    private var permission: NotificationPermission { model.alertSnapshot?.permission ?? .notDetermined }

    var body: some View {
        Form {
            // Not greyed with all alerts off: the bolus result still repeats, at the interval chosen here.
            if ceiling > .none { repeatSection }
            if ceiling == .critical { soundsSection }
        }
        .navigationTitle(Self.title(ceiling))
        .task {
            policy = await model.alertPolicy()
            loaded = true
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
                // With faBolus's own alerts off, only the kinds that still come stay live.
                .disabled(!policy.notifies(category, ceiling: ceiling))
            }
            Picker("Repeat every", selection: interval) {
                ForEach(AlertPolicy.RepeatInterval.allCases, id: \.self) { Text(repeatIntervalText($0)).tag($0) }
            }
        } header: {
            Text("Repeat until cleared")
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
                "An alarm uses the first one that’s on and allowed. With all off, alarms are only repeated notifications, "
                    + "which silent mode and a Focus can hold."
            )
        }
    }

    private var repeatFooter: String {
        let base =
            "Alarm also sounds through silent mode: pump alarms, malfunctions and the urgent low. Control-IQ’s alerts "
            + "repeat as Pump problems & reminders do."
        guard policy.repeatInterval == .never else { return base }
        return base
            + "\n\nWith Don’t repeat, an alert or alarm you miss doesn’t come back, and your pump has no screen to show "
            + "it. A bolus whose outcome is unknown still repeats every 5 minutes until it’s settled or cleared, "
            + "unless Bolus result is set to Once."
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

    private var interval: Binding<AlertPolicy.RepeatInterval> {
        Binding(
            get: { policy.repeatInterval },
            set: {
                policy.repeatInterval = $0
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

    private func save() {
        guard loaded else { return }
        let policy = policy
        Task { await model.setAlertPolicy(policy) }
    }
}

/// Loop's missed meal alert: advice, apart from the safety alerts, off until turned on, with its own pre-fill
/// switch and what the check is doing.
struct MissedMealSettingsView: View {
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
            Section {
                Toggle(NotificationBroker.Category.missedMeal.label, isOn: missedMealOn)
                if policy.isOn(.missedMeal) {
                    Toggle("Fill in the estimate", isOn: prefill)
                    LabeledContent("Status", value: model.missedMealState.text)
                    if model.missedMealState.offersRetry {
                        Button("Try reading the profile again") { Task { await model.retryMissedMealProfile() } }
                    }
                }
            } footer: {
                Text(
                    policy.allAlertsOff
                        ? "faBolus’s alerts are off."
                        : "When your glucose rises as if you ate without a bolus. It never doses."
                )
            }
        }
        // As on the notifications screen: with all of faBolus's alerts off this alert doesn't come.
        .disabled(policy.allAlertsOff)
        .navigationTitle(NotificationBroker.Category.missedMeal.label)
        .task {
            policy = await model.alertPolicy()
            loaded = true
        }
    }

    private var missedMealOn: Binding<Bool> {
        Binding(
            get: { policy.isOn(.missedMeal) },
            set: {
                policy.setOn($0, for: .missedMeal)
                guard loaded else { return }
                let policy = policy
                Task { await model.setAlertPolicy(policy) }
            })
    }

    private var prefill: Binding<Bool> {
        Binding(get: { model.settings.missedMealPrefill }, set: { model.settings.missedMealPrefill = $0 })
    }
}

/// How often an alert repeats, as the repeat picker and the Alerts & sounds row show it.
func repeatIntervalText(_ interval: AlertPolicy.RepeatInterval) -> String {
    switch interval {
    case .twoMinutes: return "2 min"
    case .fiveMinutes: return "5 min"
    case .tenMinutes: return "10 min"
    case .thirtyMinutes: return "30 min"
    case .never: return "Don’t repeat"
    }
}
