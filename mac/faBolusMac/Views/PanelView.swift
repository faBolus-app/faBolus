import MacContent
import RemoteClient
import RemoteProtocol
import SwiftUI
import faBolusCore
import faBolusDesign

/// The panel under the menu bar item.
struct PanelView: View {
    @Bindable var model: MacModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $model.tab) {
                    ForEach(MacModel.Tab.allCases, id: \.self) { tab in
                        let alerts = model.client.alerts.items.count
                        Text(tab == .alerts && alerts > 0 ? "Alerts (\(alerts))" : tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
                Menu {
                    Button("Settings…") { model.showSettings() }
                    Divider()
                    Button("Quit faBolus") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Settings and more")
            }
            .padding(12)
            Divider()
            Group {
                switch model.tab {
                case .now:
                    if let review = model.client.review {
                        ReviewView(client: model.client, review: review)
                    } else if model.client.draft != nil || model.client.armed != nil {
                        BolusView(client: model.client)
                    } else {
                        NowView(model: model)
                    }
                case .alerts: AlertsView(model: model)
                case .chart: ChartView(client: model.client, settings: model.settings)
                case .details: DetailsView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 340, height: 460)
        .onChange(of: model.tab) { model.client.acted() }
    }
}

/// Glucose, what the pump is doing, and the bolus.
struct NowView: View {
    let model: MacModel
    private var client: RemoteClient { model.client }

    var body: some View {
        VStack(spacing: 14) {
            glucose
            Text(model.linkText).font(.callout).foregroundStyle(.secondary)
            if model.link.peer == nil {
                Button("Pair an iPhone…") { model.showSettings(.iPhone) }.buttonStyle(.borderedProminent)
            }
            Spacer(minLength: 0)
            bolus
        }
        .padding(16)
    }

    @ViewBuilder private var glucose: some View {
        let now = client.now.date
        let content = MenuBarContent(
            [.glucose, .trend], snapshot: client.facts.snapshot(), alerts: 0, phoneConnected: true, delivering: false,
            now: now, ageBeside: true)
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ForEach(Array(content.pieces.enumerated()), id: \.offset) { index, piece in
                    Text(piece.text)
                        .font(.system(size: index == 0 ? 56 : 32, weight: .semibold, design: .rounded))
                        .foregroundStyle(color(piece.tone))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.4)
            if let reading = client.status?.payload.glucose, let status = client.status {
                let age = MenuBarContent.age(
                    now.addingTimeInterval(-TimeInterval(status.age(reading, now: client.now))), now)
                Text("mg/dL · \(age) ago" + (reading.value.backup ? " · backup CGM" : ""))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.spoken)
    }

    private func color(_ tone: MenuBarContent.Tone) -> Color {
        switch tone {
        case .range(let range):
            switch range {
            case .low: return AppTheme.low
            case .inRange: return AppTheme.inRange
            case .high: return AppTheme.high
            case .urgentHigh: return AppTheme.urgentHigh
            }
        case .old: return AppTheme.stale
        case .plain, .alert: return .primary
        }
    }

    @ViewBuilder private var bolus: some View {
        BolusUnderWay(client: client)
        // The phone asked about the dose just sent: going on fixes the same one for another 1, 2, 3.
        if client.sent?.isConfirmable(client.now) == true {
            Button {
                client.goOn()
            } label: {
                Text("Go on").frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.bordered)
        }
        let block = client.startBlock
        // One going already says so above, with its Cancel.
        if model.link.peer != nil, block != .requestGoing, block != .phone(.bolusInProgress) {
            VStack(spacing: 6) {
                Button {
                    if client.reviewOffered { client.beginReview() } else { client.beginBolus() }
                } label: {
                    Text(client.reviewOffered ? "Review the last bolus" : "Bolus").frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).disabled(block != nil && !client.reviewOffered)
                if !client.reviewOffered, let why = block?.text(noPumpScreen: BolusWords.noPumpScreen(client)),
                    why != model.linkText
                {
                    Text(why).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The phone's alerts, most severe first, with what the phone offers on each.
struct AlertsView: View {
    let model: MacModel
    private var client: RemoteClient { model.client }

    var body: some View {
        if client.alerts.items.isEmpty {
            ContentUnavailableView("No alerts", systemImage: "bell")
        } else {
            ScrollView {
                VStack(spacing: 10) {
                    if !client.contact.isLive(now: client.now) {
                        // The list is the last one the phone sent.
                        Text("From before the iPhone went quiet").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(client.alerts.items, id: \.id) { alert in card(alert) }
                }
                .padding(12)
            }
        }
    }

    private func card(_ alert: AlertItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(alert.title, systemImage: symbol(alert.severity)).font(.headline).foregroundStyle(
                color(alert.severity))
            Text(alert.body).font(.callout).fixedSize(horizontal: false, vertical: true)
            if alert.actions.contains(.bolus), let block = client.startBlock {
                Text(block.text(noPumpScreen: BolusWords.noPumpScreen(client))).font(.caption)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let note = client.alerts.notes[alert.id] {
                    Text(BolusWords.note(note, noPumpScreen: BolusWords.noPumpScreen(client)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if alert.actions.contains(.dismiss) { Button("Dismiss") { client.answer(alert, .dismiss) } }
                if alert.actions.contains(.bolus) {
                    // The entry, started from the phone's suggestion; it is confirmed like any other.
                    Button("Bolus") {
                        client.answer(alert, .bolus)
                        model.tab = .now
                    }
                    .buttonStyle(.borderedProminent).disabled(client.startBlock != nil)
                }
                // A clear acknowledges too, so an alert that offers both needs one button.
                if alert.dismissable {
                    Button(BolusWords.noPumpScreen(client) ? "Dismiss" : "Clear on pump") { client.clear(alert) }
                } else if alert.actions.contains(.acknowledge) {
                    Button("Acknowledge") { client.answer(alert, .acknowledge) }
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }

    private func symbol(_ severity: SeverityToken) -> String {
        switch severity {
        case .critical: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle"
        }
    }

    private func color(_ severity: SeverityToken) -> Color {
        switch severity {
        case .critical: return .red
        case .warning: return .orange
        case .info: return .primary
        }
    }
}

struct DetailsView: View {
    let model: MacModel

    var body: some View {
        let rows = DetailRow.rows(
            model.settings.details, facts: model.client.facts, alerts: model.client.alerts.items.count,
            appVersion: MacModel.version)
        if rows.isEmpty {
            ContentUnavailableView(
                "Nothing to show", systemImage: "list.bullet", description: Text("Choose rows in Settings."))
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack {
                            Text(row.label).foregroundStyle(.secondary)
                            Spacer()
                            Text(row.isOld ? "\(row.value) (old)" : row.value)
                                .fontWeight(.medium).foregroundStyle(row.isOld ? .secondary : .primary)
                                .multilineTextAlignment(.trailing)
                        }
                        .font(.callout).padding(.vertical, 7).accessibilityElement(children: .combine)
                        Divider()
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
    }
}
