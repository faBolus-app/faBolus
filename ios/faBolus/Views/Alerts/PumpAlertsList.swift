import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The pump's open alerts, each with what the phone can do about it: Clear once this pump has accepted a
/// clear, a secondary "Try clearing from phone" while that isn't known, and otherwise "Clear it on the
/// pump". All three follow the alert's one `remoteClear` value. A pump with no screen is acknowledged on
/// Dismiss, asked first as Tandem's Mobi app asks it.
struct PumpAlertsList: View {
    @Bindable var model: AppModel
    @State private var clearing: Set<String> = []
    @State private var confirming: PumpAlert?

    private var alerts: [PumpAlert] { model.display.alerts?.value ?? [] }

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
        .confirmationDialog(
            "Dismiss notification?",
            isPresented: .init(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible, presenting: confirming
        ) { alert in
            Button("Dismiss") { clear(alert) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("faBolus asks the pump to clear it. It stays listed until the pump says it's cleared.")
        }
    }

    private func row(_ alert: PumpAlert) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(alert.kind)).foregroundStyle(color(alert.kind)).font(.headline).accessibilityHidden(
                true)
            VStack(alignment: .leading, spacing: 4) {
                Text(alert.title).font(.subheadline).fontWeight(.semibold)
                if !alert.detail.isEmpty {
                    Text(alert.detail).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
                // Tandem's code for a malfunction, which its support asks for; in the app only, never posted.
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
            }
        }
        .padding(10)
        .background(color(alert.kind).opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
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

    private func icon(_ k: PumpAlertKind) -> String {
        switch k {
        case .alarm: return "exclamationmark.octagon.fill"
        case .cgmAlert: return "sensor.fill"
        case .reminder: return "bell.fill"
        case .alert: return "exclamationmark.triangle.fill"
        }
    }

    private func color(_ k: PumpAlertKind) -> Color {
        switch k {
        case .alarm: return AppTheme.low
        case .cgmAlert: return AppTheme.high
        case .reminder, .alert: return .orange
        }
    }
}

extension PumpAlert {
    /// Unique per open alert: an alarm and a malfunction on the same bit are two alerts.
    var key: String { "\(kind.rawValue)-\(id)-\(malfunctionCode.map(String.init) ?? "")" }
}

/// The Alerts tab: the pump's alerts, then the phone's own notifications that are showing.
struct AlertsScreenView: View {
    @Bindable var model: AppModel
    /// What the pump answered to an Acknowledge that dismissed its alert, when it didn't clear it.
    @State private var acknowledgeMessage: String?

    private var phoneAlerts: [ActiveAlertRow] {
        (model.alertSnapshot?.active ?? []).filter { $0.pumpAlert == nil }.map {
            ActiveAlertRow(title: $0.title, body: $0.body)
        }
    }

    /// The alerts repeating until acknowledged (a pump without its own screen), to acknowledge here.
    private var repeating: [RepeatingAlertsCard.Row] {
        (model.alertSnapshot?.active ?? []).filter(\.repeatsUntilAcknowledged).map {
            RepeatingAlertsCard.Row(identifier: $0.identifier, title: $0.title)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if !repeating.isEmpty {
                        RepeatingAlertsCard(rows: repeating) { id in
                            Task {
                                acknowledgeMessage = nil
                                let outcome = await model.acknowledgeFromApp(id)
                                acknowledgeMessage = outcome.flatMap {
                                    AlertClearOffer.message(after: $0, wording: model.pumpWording)
                                }
                            }
                        }
                    }
                    // Shown apart from the card, which goes once its alert no longer repeats.
                    if let acknowledgeMessage {
                        Text(acknowledgeMessage).font(.caption).foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if (model.display.alerts?.value ?? []).isEmpty && phoneAlerts.isEmpty {
                        ContentUnavailableView(
                            "No active alerts", systemImage: "checkmark.circle",
                            description: Text("Pump alerts and alarms will appear here.")
                        )
                        .padding(.top, 40)
                    } else {
                        PumpAlertsList(model: model)
                        ForEach(phoneAlerts, id: \.self) { a in
                            Card(icon: "iphone", tint: .orange, title: a.title) { Text(a.body).font(.subheadline) }
                        }
                        if (model.display.alerts?.value ?? []).contains(where: { $0.kind == .cgmAlert }) {
                            Text(
                                "A CGM alert like “high glucose” is condition-based: the pump keeps raising it while the reading is high, so it may come back until glucose is in range."
                            )
                            .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Alerts")
        }
    }
}

/// The alerts that repeat until acknowledged, each with a button that stops its repeat and its alarm. The
/// alert itself stays listed below while it holds. On a pump acknowledged on Dismiss, acknowledging a pump
/// alert here dismisses it on the pump too.
struct RepeatingAlertsCard: View {
    struct Row: Hashable {
        let identifier: String
        let title: String
    }

    let rows: [Row]
    let acknowledge: (String) -> Void

    var body: some View {
        Card(icon: "alarm.waves.left.and.right.fill", tint: AppTheme.low, title: "Repeating until acknowledged") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows, id: \.self) { row in
                    HStack {
                        Text(row.title).font(.subheadline)
                        Spacer(minLength: 8)
                        Button("Acknowledge") { acknowledge(row.identifier) }
                            .font(.caption).fontWeight(.semibold).buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}

private struct ActiveAlertRow: Hashable {
    let title: String
    let body: String
}
