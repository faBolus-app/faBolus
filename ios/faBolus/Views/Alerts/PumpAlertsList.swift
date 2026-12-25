import Alerts
import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The pump's open alerts, each with what the phone can do about it: Clear once this pump has accepted a clear, a
/// secondary "Try clearing from phone" while that isn't known, and otherwise "Clear it on the pump". All three follow
/// the alert's one `remoteClear` value. Clearing also stops an alert that repeats. On a pump with no screen it is asked
/// first. The most urgent is first, and none is ever joined with another, even when one low sets off several.
struct PumpAlertsList: View {
    @Bindable var model: AppModel
    /// Each alert links to the page that says where it comes from and what else warns of the same thing.
    var linksToSettings = false
    @State private var clearing: Set<String> = []
    @State private var confirming: PumpAlert?

    private var alerts: [PumpAlert] { Self.mostUrgentFirst(model.display.alerts?.value ?? []) }

    /// Alarms and malfunctions, then lows, then the rest, each in the pump's order.
    static func mostUrgentFirst(_ alerts: [PumpAlert]) -> [PumpAlert] {
        [0, 1, 2, 3].flatMap { rank in alerts.filter { Self.rank($0) == rank } }
    }

    private static func rank(_ alert: PumpAlert) -> Int {
        if alert.isMalfunction || alert.kind == .alarm { return 0 }
        switch PumpAlertSwitch(alert) {
        case .fixedLow, .lowGlucose: return 1
        case .controlIQLow, .falling: return 2
        default: return 3
        }
    }

    /// When the list was read, while it's older than the pump-status window: the pump may show other
    /// alerts by now.
    private var readAge: String? {
        guard let read = model.display.alerts else { return nil }
        let display = model.pumpDisplay(now: model.now)
        guard read.valueIfFresh(within: model.freshness.pumpStatusStaleAfter, now: model.now) == nil else { return nil }
        return display.age(read.measuredAt)
    }

    /// A clear needs the pump connected.
    private var canClear: Bool { model.pump.link == .connected }

    /// Something for `alert` is with the pump: this tab's own press, or a clear from elsewhere in the app (the
    /// full-screen alarm's Acknowledge), which the model tracks.
    private func busy(_ alert: PumpAlert) -> Bool { clearing.contains(alert.key) || model.alertClearUnderWay(alert) }

    var body: some View {
        VStack(spacing: 8) {
            if let readAge, !alerts.isEmpty {
                Text("Read from the pump \(readAge). \(model.pumpWording.checkCurrentAlerts)")
                    .font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(alerts, id: \.key) { alert in row(alert) }
        }
        .alert(
            confirming.map { "Clear “\($0.title)”?" } ?? "",
            isPresented: .init(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming
        ) { alert in
            Button("Clear") { clear(alert) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It stays listed until the pump says it’s cleared.")
        }
    }

    private func row(_ alert: PumpAlert) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon(alert).foregroundStyle(color(alert)).font(.headline).accessibilityHidden(
                true)
            VStack(alignment: .leading, spacing: 4) {
                Text(alert.title).font(.subheadline).fontWeight(.semibold)
                Text("From your pump").font(.caption).foregroundStyle(.secondary)
                if !alert.detail.isEmpty {
                    Text(alert.detail).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
                // A malfunction's code, which Tandem's support asks for; in the app only, never posted.
                if let code = alert.faultCode {
                    Text("Code \(code)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                switch AlertClearOffer(alert) {
                case .clear: EmptyView()
                case .tryFromPhone:
                    Button("Try clearing from phone") { clear(alert) }
                        .font(.caption).buttonStyle(.borderless).disabled(busy(alert) || !canClear)
                case .clearOnPump:
                    // A malfunction on a pump with no screen can't be cleared anywhere: its text says what to do.
                    if !(alert.isMalfunction && model.pump.capabilities.controls == .phoneIsDisplay) {
                        Text(model.pumpWording.clearOnPump).font(.caption).foregroundStyle(.secondary)
                    }
                }
                // Kept by the model, so a full-screen alarm's Acknowledge the pump didn't take says so here too.
                if let message = model.alertClearMessage(alert) {
                    Text(message).font(.caption).foregroundStyle(.orange)
                }
                if alert.isMalfunction, let outcome = model.malfunctionAcknowledgement(alert) {
                    Text(PumpMalfunctionCopy.acknowledgement(outcome)).font(.caption).foregroundStyle(
                        outcome == .cleared ? Color.secondary : Color.orange)
                }
                // A malfunction's acknowledgement to a pump with no screen, offered again until the pump takes it.
                if model.malfunctionNeedsAcknowledging(alert) {
                    Button(PumpMalfunctionCopy.acknowledgeButton) { acknowledge(alert) }
                        .font(.caption).buttonStyle(.borderless).disabled(busy(alert) || !canClear)
                }
                // Not one the phone can clear, but one it is repeating: the repeat can still be stopped.
                if AlertClearOffer(alert) != .clear, let repeating = repeating(alert) {
                    Button("Stop repeating") { Task { await model.acknowledgeAlert(repeating) } }
                        .font(.caption).buttonStyle(.borderless)
                }
                if linksToSettings {
                    NavigationLink(value: Self.settingsPage(alert)) {
                        HStack(spacing: 4) {
                            Text("Alert settings")
                            Image(systemName: "chevron.forward").imageScale(.small)
                        }
                        .font(.caption)
                    }
                    .accessibilityLabel("Settings for \(alert.title)")
                }
            }
            Spacer(minLength: 8)
            if AlertClearOffer(alert) == .clear {
                Button {
                    if model.pump.capabilities.acknowledgesAlertsOnDismiss { confirming = alert } else { clear(alert) }
                } label: {
                    if busy(alert) {
                        ProgressView()
                    } else {
                        Text(model.pumpWording.clearButton).font(.caption).fontWeight(.semibold)
                    }
                }
                .buttonStyle(.bordered).disabled(busy(alert) || !canClear)
                .accessibilityLabel("\(model.pumpWording.clearButton) \(alert.title)")
            }
        }
        .padding(10)
        .background(color(alert).opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func clear(_ alert: PumpAlert) {
        clearing.insert(alert.key)
        Task {
            _ = await model.dismiss(alert)
            clearing.remove(alert.key)
        }
    }

    private func acknowledge(_ alert: PumpAlert) {
        clearing.insert(alert.key)
        Task {
            await model.acknowledgeMalfunction(alert)
            clearing.remove(alert.key)
        }
    }

    /// The notification repeating for `alert`, if one is.
    private func repeating(_ alert: PumpAlert) -> String? {
        (model.alertSnapshot?.active ?? []).first { $0.pumpAlert?.key == alert.key && $0.repeatsUntilAcknowledged }?
            .identifier
    }

    static func settingsPage(_ alert: PumpAlert) -> AppPage {
        switch PumpAlertSwitch(alert)?.topic {
        case .low: return .lowAlerts
        case .high: return .highAlerts
        case .sensor: return .sensorAlerts
        case nil: return .pumpProblemAlerts
        }
    }

    private func icon(_ alert: PumpAlert) -> Image {
        if PumpAlertSwitch(alert) == .sensor { return SensorFigure(model.pumpCGMSensor).symbol }
        switch alert.kind {
        case .alarm: return Image(systemName: "exclamationmark.octagon.fill")
        case .reminder: return Image(systemName: "bell.fill")
        case .cgmAlert, .alert: return Image(systemName: "exclamationmark.triangle.fill")
        }
    }

    /// Red for an alarm and for a low that is here, orange for the rest: the most urgent never looks the mildest.
    private func color(_ alert: PumpAlert) -> Color {
        if alert.isMalfunction || alert.kind == .alarm { return AppTheme.low }
        switch PumpAlertSwitch(alert) {
        case .fixedLow, .lowGlucose: return AppTheme.low
        default: return .orange
        }
    }
}

extension PumpAlert {
    /// Unique per open alert: an alarm and a malfunction on the same bit are two alerts.
    var key: String { "\(kind.rawValue)-\(id)-\(malfunctionCode.map(String.init) ?? "")" }
}

/// Home's bell: the pump's open alerts, then faBolus's own that are showing.
struct AlertsScreenView: View {
    @Bindable var model: AppModel

    private var pumpAlerts: [PumpAlert] { model.display.alerts?.value ?? [] }
    private var ownAlerts: [ActiveAlert] { (model.alertSnapshot?.active ?? []).filter { $0.pumpAlert == nil } }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if pumpAlerts.isEmpty && ownAlerts.isEmpty {
                    ContentUnavailableView(
                        "No open alerts", systemImage: "checkmark.circle",
                        description: Text("Your pump’s alerts and faBolus’s own show here.")
                    )
                    .padding(.top, 40)
                }
                PumpAlertsList(model: model, linksToSettings: true)
                ForEach(ownAlerts, id: \.identifier) { alert in
                    OwnAlertCard(title: alert.title, text: alert.body, repeats: alert.repeatsUntilAcknowledged) {
                        Task { _ = await model.acknowledgeFromApp(alert.identifier) }
                    }
                }
                if pumpAlerts.contains(where: { PumpAlertSwitch($0)?.topic == .high }) {
                    Text("A high glucose alert may come back until your glucose is in range.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("Alerts")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: AppPage.alerts) { Image(systemName: "gearshape") }
                    .accessibilityLabel("Alert settings")
            }
        }
    }
}

/// One of faBolus's own alerts. One that repeats until it is seen stops with Clear, and stays listed while it holds.
struct OwnAlertCard: View {
    let title: String
    let text: String
    var repeats = false
    let clear: () -> Void

    var body: some View {
        Card(icon: "iphone", tint: .orange, title: title) {
            Text("From faBolus").font(.caption).foregroundStyle(.secondary)
            Text(text).font(.subheadline)
            if repeats { Button("Clear", action: clear).buttonStyle(.bordered).accessibilityLabel("Clear \(title)") }
        }
    }
}
