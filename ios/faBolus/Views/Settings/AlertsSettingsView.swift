import Alerts
import HueLights
import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The stored alert policy as a page edits it: read each time the page shows, so it follows what another page changed,
/// and saved whole on each change.
@MainActor @Observable
final class AlertPolicyDraft {
    private(set) var policy: AlertPolicy
    private var loaded = false

    /// `policy` is what shows until the model's is read.
    init(_ policy: AlertPolicy = AlertPolicy()) { self.policy = policy }

    func load(_ model: AppModel) async {
        policy = await model.alertPolicy()
        loaded = true
    }

    func change(_ model: AppModel, _ edit: (inout AlertPolicy) -> Void) {
        edit(&policy)
        guard loaded else { return }
        let policy = policy
        Task { await model.setAlertPolicy(policy) }
    }

    /// One category's switch.
    func isOn(_ category: NotificationBroker.Category, _ model: AppModel) -> Binding<Bool> {
        Binding(
            get: { self.policy.isOn(category) }, set: { on in self.change(model) { $0.setOn(on, for: category) } })
    }

    /// The switch of one of the pump's own alerts, on a pump that clears them on its own screen.
    func isOn(_ alert: PumpAlertSwitch, _ model: AppModel) -> Binding<Bool> {
        Binding(get: { self.policy.isOn(alert) }, set: { on in self.change(model) { $0.setOn(on, for: alert) } })
    }
}

extension AppModel {
    /// A pump is paired and hasn't said yet what it is, as after each launch until it connects. What it can do isn't known,
    /// so a page says it is waiting rather than show the wrong pump's.
    var awaitsPumpModel: Bool { pairing != nil && pump.model == .unknown }

    /// The pump has no screen of its own, by what it says or, until it connects, by the pairing.
    var pumpHasNoScreen: Bool {
        guard let pairing else { return false }
        return (awaitsPumpModel ? pairing.model.capabilities : pump.capabilities).controls == .phoneIsDisplay
    }

    /// A pump with no screen is paired, and its own note hasn't been shown: the one read before pairing says only what
    /// holds for every pump.
    var owesScreenlessNote: Bool { pumpHasNoScreen && !settings.screenlessNoteShown }

    /// The pump's alerts can only be cleared here, so none can be turned off here.
    var clearsPumpAlertsHere: Bool {
        guard awaitsPumpModel else { return alertEscalationCeiling > .none }
        return (pairing?.model.capabilities.maxAlertEscalation ?? .none) > .none
    }
}

extension AppModel {
    /// The pump's own setting for `alert` is changed from faBolus, so the alert can be turned off there. The rest a pump
    /// with no screen always raises, and always shows here.
    func canChangeOnPump(_ alert: PumpAlertSwitch) -> Bool {
        guard offersPumpCGMAlerts else { return false }
        switch alert {
        case .controlIQLow, .controlIQHigh, .fixedLow: return false
        case .lowGlucose, .falling, .highGlucose, .rising, .sensor: return true
        }
    }
}

/// The first thing a page of the pump's alerts says on a pump with its own screen: what choosing here doesn't do.
struct PumpSoundsAnywayNote: View {
    static let text = "The pump sounds these whatever you choose here. Choose which this iPhone shows too."

    var body: some View { Section { Text(Self.text).font(.subheadline) } }
}

/// Settings › Alerts: the pump's alerts by what they warn of, then faBolus's own. No two are ever joined: a page lists
/// each alert that can warn of the same thing.
struct AlertsSettingsView: View {
    @Bindable var model: AppModel
    @State private var draft = AlertPolicyDraft()

    private var policy: AlertPolicy { draft.policy }

    var body: some View {
        Form {
            if let problem = model.alertSnapshot.flatMap({ NotificationProblem($0.permission) }) {
                NotificationProblemSection(problem: problem, phoneIsDisplay: model.clearsPumpAlertsHere)
            }
            Section {
                QuietNowRow(model: model)
                PageRow("Turn on with a Focus or Shortcut", .focus)
                Toggle(model.clearsPumpAlertsHere ? "faBolus’s own alerts" : "Alerts on this iPhone", isOn: alertsOn)
            } footer: {
                Text(footer)
            }
            Section("From your pump") {
                PageRow(PumpAlertSwitch.Topic.low.title, .lowAlerts, note: shown(.low))
                PageRow(PumpAlertSwitch.Topic.high.title, .highAlerts, note: shown(.high))
                PageRow(PumpAlertSwitch.Topic.sensor.title, .sensorAlerts, note: shown(.sensor))
                PageRow("Pump problems & reminders", .pumpProblemAlerts, note: problemsShown)
            }
            Section {
                PageRow("Bolus results", .bolusResults, value: "Always on")
                Group {
                    PageRow("Pump connection", .pumpConnection, value: disconnectDelayText(policy.pumpDisconnectDelay))
                    PageRow(
                        "Backup CGM urgent low", .backupUrgentLow,
                        value: model.chosenBackupSourceID == nil
                            ? "Not set up" : onOff(policy.isOn(.urgentLowGlucose)))
                    PageRow("Meal & bedtime checks", .checks, value: checksText)
                    if !model.otherNotices.isEmpty { PageRow("Other notices", .otherNotices) }
                }
                .disabled(policy.allAlertsOff)
            } header: {
                Text("From faBolus on this iPhone")
            } footer: {
                Text("Your watch and Mac repeat what this iPhone announces.")
            }
            Section {
                PageRow("Alerts while quiet", .alertsWhileQuiet)
                if model.clearsPumpAlertsHere {
                    PageRow(
                        AlertRepeatSettingsView.title(model.alertEscalationCeiling), .repeats,
                        value: repeatIntervalText(policy.repeatInterval))
                }
                NavigationLink(value: AppPage.permissions) {
                    LabeledContent("iPhone permissions") {
                        if warnsOfAlarms {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                .accessibilityLabel("Needs attention")
                        }
                    }
                }
                PageRow("Still getting alerts?", .stillAlerting)
            }
        }
        .navigationTitle("Alerts")
        .task { await draft.load(model) }
    }

    private var footer: String {
        if model.clearsPumpAlertsHere {
            return "Quiet is for this iPhone and your watch: the pump still sounds. Your pump’s alerts always come, "
                + "because you clear them here. While quiet they arrive silently, even lows, except alarms and any you "
                + "let through."
        }
        if policy.allAlertsOff {
            return "No alarms or notifications, not even for a pump alarm or an urgent low. Only bolus results still "
                + "come, here and on the watch. The app still shows pump alerts, and an unknown bolus outcome still "
                + "blocks the next bolus until it’s settled."
        }
        return "Quiet is for this iPhone and your watch: the pump still sounds. While quiet, its low alerts arrive "
            + "silently here unless you let them through."
    }

    /// How many of a page's alerts come, never just "Off": the pump sounds them whatever is set here.
    private func shown(_ topic: PumpAlertSwitch.Topic) -> String {
        if model.clearsPumpAlertsHere {
            let settable = topic.alerts.filter { model.canChangeOnPump($0) }.count
            // The sensor's row stands for several alerts, one of which can be set.
            let always = topic == .sensor ? 1 : topic.alerts.count - settable
            return settable == 0 ? "Always alert you" : "\(always) always on, \(settable) you can change"
        }
        return shownText(hidden: topic.alerts.filter { !policy.isOn($0) }.count, of: topic.alerts.count)
    }

    private var problemsShown: String {
        guard model.clearsPumpAlertsHere else { return shownText(hidden: policy.isOn(.pumpAlert) ? 0 : 1, of: 1) }
        return model.offersPumpAlerts ? "Problems always on, reminders you can change" : "Always alert you"
    }

    private func shownText(hidden: Int, of count: Int) -> String {
        if policy.allAlertsOff || hidden == count { return count == 1 ? "Hidden here" : "All hidden here" }
        if hidden == 0 { return count == 1 ? "Shown here" : "All shown here" }
        return "\(hidden) hidden here"
    }

    private var checksText: String {
        let on = [policy.isOn(.missedMeal), model.settings.bedtimeCheck.isOn].filter { $0 }.count
        return on == 0 ? "Off" : "\(on) on"
    }

    /// The permissions page's warning that an alarm has nothing to sound through silent mode, shown here too.
    private var warnsOfAlarms: Bool {
        AlarmWarning(
            permission: model.alertSnapshot?.permission ?? .notDetermined, policy: policy,
            ceiling: model.alertEscalationCeiling) != nil
    }

    private var alertsOn: Binding<Bool> {
        Binding(get: { !policy.allAlertsOff }, set: { on in draft.change(model) { $0.allAlertsOff = !on } })
    }
}

/// The pump's alerts for lows, for highs or for the sensor, each on its own row, and where they reach the user. A pump
/// with no screen gets no switches: one hidden here couldn't be cleared. Its alerts are turned off on the pump itself,
/// from the same rows.
struct GlucoseAlertsView: View {
    @Bindable var model: AppModel
    let topic: PumpAlertSwitch.Topic
    @State private var draft: AlertPolicyDraft
    @State private var readSince: Date?

    init(model: AppModel, topic: PumpAlertSwitch.Topic, policy: AlertPolicy = AlertPolicy(), readSince: Date? = nil) {
        self.model = model
        self.topic = topic
        _draft = State(initialValue: AlertPolicyDraft(policy))
        _readSince = State(initialValue: readSince)
    }

    private var policy: AlertPolicy { draft.policy }
    private var alerts: [PumpAlertSwitch] { topic.alerts }

    var body: some View {
        Form {
            if model.clearsPumpAlertsHere {
                Section {
                    ForEach(alerts.filter { !model.canChangeOnPump($0) }, id: \.self) { always($0.label, note($0)) }
                    if topic == .sensor, model.offersPumpCGMAlerts {
                        always("Other sensor problems", "A sensor that ends or fails")
                    }
                } header: {
                    Text("Always alert you")
                } footer: {
                    Text((several.isEmpty ? "" : several + " ") + "Clear them here in faBolus.")
                }
                if alerts.contains(where: model.canChangeOnPump) {
                    Section {
                        ForEach(alerts.filter(model.canChangeOnPump), id: \.self) { pumpRow($0) }
                    } header: {
                        Text("You can change")
                    } footer: {
                        Text("Saved on your pump. Also in Pump › Alerts & sounds.")
                    }
                }
            } else {
                PumpSoundsAnywayNote()
                Section {
                    ForEach(alerts, id: \.self) { alert in
                        Toggle(isOn: draft.isOn(alert, model)) {
                            Text(alert.label)
                            Text(note(alert))
                        }
                    }
                    .disabled(policy.allAlertsOff)
                } header: {
                    Text("Show on this iPhone")
                } footer: {
                    if policy.allAlertsOff {
                        Text("Alerts on this iPhone are off.")
                    } else if !several.isEmpty {
                        Text(several)
                    }
                }
            }
            if topic == .low {
                Section("From faBolus") {
                    PageRow(
                        "Backup CGM urgent low", .backupUrgentLow,
                        value: model.chosenBackupSourceID == nil
                            ? "Not set up" : onOff(policy.isOn(.urgentLowGlucose) && !policy.allAlertsOff),
                        note: "Only while the pump has no reading")
                }
            }
            AlertReachSection(
                model: model, policy: policy, categories: Array(Set(alerts.map(\.category))), alerts: alerts,
                lights: lights,
                note: quietNote)
        }
        .navigationTitle(topic.title)
        .task {
            await draft.load(model)
            guard model.offersPumpCGMAlerts else { return }
            await readCGMAlertsFromNow($readSince, model)
        }
        .onChange(of: model.pump.link) { _, link in
            if model.offersPumpCGMAlerts { readCGMAlertsAgain(on: link, model) }
        }
    }

    /// How the lights group them: a rate alert isn't a low or a high one.
    private var lights: [HueReachLine] {
        switch topic {
        case .low: [HueReachLine(.lowGlucose), HueReachLine(.other, "Falling alerts")]
        case .high: [HueReachLine(.highGlucose), HueReachLine(.other, "Rising alerts")]
        case .sensor: [HueReachLine(.other)]
        }
    }

    /// What quiet mode does to the pump's lows, the alert it matters most for.
    private var quietNote: String? {
        guard topic == .low, !policy.allAlertsOff || model.clearsPumpAlertsHere else { return nil }
        guard alerts.contains(where: { !policy.alertsWhileQuiet($0) }) else { return nil }
        let all = alerts.allSatisfy { !policy.alertsWhileQuiet($0) }
        return (all ? "Your pump’s low alerts" : "Some of your pump’s low alerts")
            + " arrive silently on this iPhone while quiet. The pump still sounds."
    }

    private var several: String {
        topic == .low ? "One low can set off several." : topic == .high ? "One high can set off several." : ""
    }

    /// When the pump raises it.
    private func note(_ alert: PumpAlertSwitch) -> String {
        let here = model.offersPumpCGMAlerts
        switch alert {
        case .controlIQLow: return "Expects a low in 15 min"
        case .controlIQHigh: return "High despite more insulin"
        case .lowGlucose: return here ? "Under your level" : "Level set on the pump"
        case .highGlucose: return here ? "Over your level" : "Level set on the pump"
        case .fixedLow: return "The pump’s own level"
        case .falling, .rising: return here ? "Over your rate" : "Rate set on the pump"
        case .sensor: return "No readings, or a sensor that ends or fails"
        }
    }

    /// An alert that can be set, or turned off, on the pump opens its page there (`canChangeOnPump`).
    @ViewBuilder private func pumpRow(_ alert: PumpAlertSwitch) -> some View {
        switch alert {
        case .lowGlucose: level(alert, .low)
        case .highGlucose: level(alert, .high)
        case .falling: rate(alert, .fall)
        case .rising: rate(alert, .rise)
        case .sensor:
            NavigationLink {
                CGMOutOfRangeAlertView(model: model)
            } label: {
                LabeledContent("No sensor readings", value: model.cgmOutOfRangeSummary(readSince: readSince))
            }
        case .controlIQLow, .controlIQHigh, .fixedLow: always(alert.label, note(alert))
        }
    }

    private func level(_ alert: PumpAlertSwitch, _ kind: PumpCGMGlucoseAlertKind) -> some View {
        NavigationLink {
            CGMGlucoseAlertView(model: model, kind: kind)
        } label: {
            row(alert.label, note(alert), model.cgmGlucoseSummary(kind, readSince: readSince))
        }
    }

    private func rate(_ alert: PumpAlertSwitch, _ kind: PumpCGMRateAlertKind) -> some View {
        NavigationLink {
            CGMRateAlertView(model: model, kind: kind)
        } label: {
            row(alert.label, note(alert), model.cgmRateSummary(kind, readSince: readSince))
        }
    }

    private func always(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ title: String, _ note: String, _ value: String) -> some View {
        LabeledContent {
            Text(value)
        } label: {
            Text(title)
            Text(note)
        }
    }
}

/// Where a page's alerts reach the user: the pump, the phone and watch, while quiet, and the lights. The last three are
/// set for a whole kind of alert, so the rows open the page that sets them.
struct AlertReachSection: View {
    @Bindable var model: AppModel
    let policy: AlertPolicy
    let categories: [NotificationBroker.Category]
    /// The page's alerts with a choice of their own while quiet; the rest go by `categories`.
    var alerts: [PumpAlertSwitch] = []
    /// The lights' groups the page's alerts are in, the page's main one first.
    let lights: [HueReachLine]
    var note: String?

    var body: some View {
        Section {
            if model.offersPumpSounds {
                PageRow("Pump", .pumpSounds, value: "Its own sound")
            } else {
                LabeledContent("Pump", value: "Its own sound")
            }
            if model.clearsPumpAlertsHere {
                PageRow("iPhone and watch", .repeats, value: phone)
            } else {
                LabeledContent("iPhone and watch", value: policy.allAlertsOff ? "Off" : "Once")
            }
            PageRow("When quiet", .alertsWhileQuiet, value: quiet)
            if let main = lights.first {
                PageRow("Hue lights", .hue, value: reach(main.group), note: otherLights(than: main))
            }
        } header: {
            Text("Where they reach you")
        } footer: {
            if let note { Text(note) }
        }
    }

    private var phone: String {
        let ceiling = model.alertEscalationCeiling
        let most =
            categories.map { min(policy.escalationLimit(for: $0), $0.maxEscalation, ceiling) }.max() ?? .none
        guard most > .none, policy.repeatInterval != .never else { return "Once" }
        return "Every " + repeatIntervalText(policy.repeatInterval)
    }

    private var quiet: String {
        let alerting = alerts.isEmpty ? categories.map(policy.alertsWhileQuiet) : alerts.map(policy.alertsWhileQuiet)
        if !alerting.contains(true) { return "Silent" }
        return alerting.contains(false) ? "Some still alert" : "Still alerts"
    }

    /// The alerts here that light differently from the page's main ones, or nil when all light alike.
    private func otherLights(than main: HueReachLine) -> String? {
        let others = lights.filter { $0.what != nil && reach($0.group) != reach(main.group) }
        guard !others.isEmpty else { return nil }
        return others.compactMap { line in line.what.map { "\($0): \(reach(line.group))" } }.joined(separator: "\n")
    }

    /// The color an alert in `group` shows and when, or that it shows none.
    private func reach(_ group: HueAlertGroup) -> String {
        let hue = model.hueLights
        let color = hue.settings.style(for: group).color.label
        switch hue.settings.reach(of: group, paired: hue.bridge != nil) {
        case .notSetUp: return "Not set up"
        case .never: return "Off"
        case .always: return color
        case .byDay: return "\(color), by day"
        case .atNight: return "\(color), at night"
        }
    }
}

/// One of the lights' alert groups on a page, named where it isn't the page's main one.
struct HueReachLine: Hashable {
    let group: HueAlertGroup
    let what: String?

    init(_ group: HueAlertGroup, _ what: String? = nil) {
        self.group = group
        self.what = what
    }
}

/// Every other pump alert: alarms, malfunctions, low insulin, the battery and the pump's reminders.
struct PumpProblemAlertsView: View {
    @Bindable var model: AppModel
    @State private var draft = AlertPolicyDraft()

    var body: some View {
        Form {
            if model.clearsPumpAlertsHere {
                Section {
                    Text("Alarms, malfunctions and other pump alerts")
                } header: {
                    Text("Always alert you")
                } footer: {
                    Text("Clear them here in faBolus.")
                }
                if model.offersPumpAlerts {
                    Section {
                        PageRow("Low insulin & reminders", .pumpReminders)
                    } header: {
                        Text("You can change")
                    } footer: {
                        Text("Saved on your pump.")
                    }
                }
            } else {
                PumpSoundsAnywayNote()
                Section {
                    Toggle(isOn: draft.isOn(.pumpAlert, model)) {
                        Text("Pump problems & reminders")
                        Text("Alarms, low insulin, battery and more")
                    }
                    .disabled(draft.policy.allAlertsOff)
                } header: {
                    Text("Show on this iPhone")
                } footer: {
                    if draft.policy.allAlertsOff { Text("Alerts on this iPhone are off.") }
                }
            }
            AlertReachSection(
                model: model, policy: draft.policy, categories: [.pumpAlert],
                lights: [
                    HueReachLine(.pumpAlarm), HueReachLine(.pumpSupplies, "Low battery or insulin"),
                    HueReachLine(.other, "Reminders and the rest")
                ])
        }
        .navigationTitle("Pump problems & reminders")
        // Too long for a large title, which would cut it.
        .navigationBarTitleDisplayMode(.inline)
        .task { await draft.load(model) }
    }
}

/// How a bolus ended. The result itself has no switch: no other app can tell the user.
struct BolusResultAlertsView: View {
    @Bindable var model: AppModel
    @State private var draft = AlertPolicyDraft()

    var body: some View {
        Form {
            Section {
                LabeledContent(NotificationBroker.Category.bolusReconciliation.label, value: "Always on")
                Group {
                    Toggle(isOn: draft.isOn(.bolusDeliveryFailed, model)) {
                        Text(NotificationBroker.Category.bolusDeliveryFailed.label)
                    }
                    Toggle(isOn: draft.isOn(.remoteBolusRejected, model)) {
                        Text(NotificationBroker.Category.remoteBolusRejected.label)
                        Text("Asked for on the watch or Mac")
                    }
                }
                .disabled(draft.policy.allAlertsOff)
            } footer: {
                Text(
                    "A bolus’s result, and the notice when its outcome is unknown, always come: no other app can tell "
                        + "you how your bolus ended.")
            }
        }
        .navigationTitle("Bolus results")
        .task { await draft.load(model) }
    }
}

/// The pump out of reach, or its link dropping again and again.
struct PumpConnectionAlertsView: View {
    @Bindable var model: AppModel
    @State private var draft = AlertPolicyDraft()

    var body: some View {
        Form {
            Section {
                Picker(NotificationBroker.Category.pumpDisconnect.label, selection: delay) {
                    ForEach(AlertPolicy.PumpDisconnectDelay.allCases, id: \.self) {
                        Text(disconnectDelayText($0)).tag($0)
                    }
                }
                Toggle(
                    NotificationBroker.Category.pumpConnectionUnstable.label,
                    isOn: draft.isOn(.pumpConnectionUnstable, model))
            } footer: {
                if let reminders = disconnectRemindersText(draft.policy.pumpDisconnectDelay) { Text(reminders) }
            }
        }
        .disabled(draft.policy.allAlertsOff)
        .navigationTitle("Pump connection")
        .task { await draft.load(model) }
    }

    private var delay: Binding<AlertPolicy.PumpDisconnectDelay> {
        Binding(
            get: { draft.policy.pumpDisconnectDelay },
            set: { delay in draft.change(model) { $0.pumpDisconnectDelay = delay } })
    }
}

/// faBolus's one glucose alert of its own.
struct BackupUrgentLowView: View {
    @Bindable var model: AppModel
    @State private var draft = AlertPolicyDraft()

    var body: some View {
        Form {
            Section {
                Toggle("Backup CGM urgent low", isOn: draft.isOn(.urgentLowGlucose, model))
                    .disabled(draft.policy.allAlertsOff)
            } footer: {
                Text(
                    "At \(model.settings.glucoseUnit.format(mgdl: 55)) mg/dL or lower on the backup CGM, only while "
                        + "the pump has no reading.")
            }
            Section { PageRow("Backup CGM", .backupCGM, value: model.backupCGMName ?? "Not set up") }
            AlertReachSection(
                model: model, policy: draft.policy, categories: [.urgentLowGlucose],
                lights: [HueReachLine(.lowGlucose)])
        }
        .navigationTitle("Backup CGM urgent low")
        .task { await draft.load(model) }
    }
}

/// The two checks faBolus makes when asked to.
struct ChecksView: View {
    @Bindable var model: AppModel
    @State private var draft = AlertPolicyDraft()

    var body: some View {
        Form {
            Section {
                PageRow(
                    NotificationBroker.Category.missedMeal.label, .missedMeal,
                    value: onOff(draft.policy.isOn(.missedMeal)), note: "Glucose rises as if you ate")
                PageRow(
                    NotificationBroker.Category.bedtimeCheck.label, .bedtimeCheck,
                    value: onOff(model.settings.bedtimeCheck.isOn), note: "What may alert overnight")
            }
        }
        .navigationTitle("Meal & bedtime checks")
        .task { await draft.load(model) }
    }
}

extension AppModel {
    /// The notices with nowhere else to be that this pump and phone can send; with none, their page isn't offered.
    var otherNotices: [NotificationBroker.Category] {
        [.pumpClock, .controlIQFocus, .watchStuck].filter(alertSwitches.contains)
    }
}

/// The notices with nowhere else to be.
struct OtherNoticesView: View {
    @Bindable var model: AppModel
    @State private var draft = AlertPolicyDraft()

    var body: some View {
        Form {
            Section {
                ForEach(model.otherNotices, id: \.self) { category in
                    Toggle(category.label, isOn: draft.isOn(category, model))
                }
            }
        }
        .disabled(draft.policy.allAlertsOff)
        .navigationTitle("Other notices")
        .task { await draft.load(model) }
    }
}

/// Why an alert can still come with everything here off, which no single switch explains.
struct StillAlertingView: View {
    @Bindable var model: AppModel

    var body: some View {
        List {
            Section("The pump beeps or vibrates") {
                Label("It sounds its own alerts, whatever is set here.", systemImage: "speaker.wave.2")
                Label("Control-IQ high and low alerts can’t be turned off.", systemImage: "lock")
                if model.offersPumpSounds { PageRow("Pump sounds & snooze", .pumpSounds) }
            }
            Section("faBolus shows an alert") {
                Label("Home lists the pump’s open alerts even with notifications off.", systemImage: "house")
                Label {
                    Text("Bolus results always come.")
                } icon: {
                    StatusFigure.bolus.symbol
                }
                if model.clearsPumpAlertsHere {
                    Label("Your pump’s alerts always come, because you clear them here.", systemImage: "iphone")
                    Label("A pump alarm fills the screen until you clear it.", systemImage: "exclamationmark.triangle")
                }
            }
            Section("Something else alerts you") {
                Label("Your CGM’s own app has separate alerts.", systemImage: "app.badge")
                Label("Hue lights follow the pump, not these switches.", systemImage: "lightbulb")
                PageRow("Hue lights", .hue)
            }
        }
        .navigationTitle("Still getting alerts?")
    }
}

/// What iOS has off for faBolus's notifications, with the way to turn it back on.
struct NotificationProblemSection: View {
    let problem: NotificationProblem
    let phoneIsDisplay: Bool

    var body: some View {
        Section {
            Text(problem.body(phoneIsDisplay: phoneIsDisplay))
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        } header: {
            Text(problem.title)
        }
    }
}

func onOff(_ on: Bool) -> String { on ? "On" : "Off" }

/// When "Pump disconnected" comes again after the first, which are the steps past the user's delay
/// (`DisconnectEscalation.schedule`).
func disconnectRemindersText(_ delay: AlertPolicy.PumpDisconnectDelay) -> String? {
    guard delay != .never else { return "faBolus won’t tell you when it loses the pump." }
    let later = DisconnectEscalation.schedule(delay: delay, wording: .ownScreen).dropFirst()
        .map { "\(Int($0.afterSeconds / 60))" }
    guard !later.isEmpty else { return nil }
    return "Reminds you again \(later.joined(separator: " and ")) minutes after the pump disconnected."
}

func disconnectDelayText(_ delay: AlertPolicy.PumpDisconnectDelay) -> String {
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
