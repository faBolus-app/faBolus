import MacContent
import RemoteClient
import RemoteProtocol
import SwiftUI
import faBolusCore
import faBolusDesign

/// The panel under the menu bar item.
struct PanelView: View {
    static let size = CGSize(width: 340, height: 385)
    @Bindable var model: MacModel

    /// One size whatever it shows, or for the slim one a size for each screen: it changes when the user goes to another,
    /// and by the room an alert takes under the first. One width, so neither moves it.
    static func size(for model: MacModel) -> CGSize {
        guard model.settings.isSlim else { return size }
        let client = model.client
        let height: CGFloat
        switch model.shown {
        // What there is to review isn't cut short.
        case .review: height = size.height
        case .bolus: height = client.canCancel || client.sent?.isUnresolved == true ? 370 : 296
        case .tab(.now): height = SlimView.height + (client.alerts.items.isEmpty ? 0 : SlimView.alertHeight)
        case .tab(.chart): height = 240
        case .tab(.alerts), .tab(.details): height = 290
        }
        return CGSize(width: size.width, height: height)
    }

    var body: some View {
        let size = Self.size(for: model)
        Group {
            // A bolus or a review has the panel to itself until it's done or gone back from.
            switch model.shown {
            case .review(let review): ReviewView(client: model.client, review: review)
            case .bolus: BolusView(client: model.client)
            case .tab(let tab):
                if !model.settings.isSlim {
                    tabs
                } else if tab == .now {
                    SlimView(model: model)
                } else {
                    SlimPage(model: model) { content }
                }
            }
        }
        .environment(\.isSlim, model.settings.isSlim)
        .frame(width: size.width, height: size.height)
        .onChange(of: model.tab) { model.client.acted() }
    }

    private var tabs: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $model.tab) {
                    ForEach(MacModel.Tab.allCases, id: \.self) { Text(model.title($0)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                PanelMenu(model: model)
            }
            .padding(12)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .now: NowView(model: model)
        case .alerts: AlertsView(model: model)
        case .chart: ChartView(client: model.client, settings: model.settings)
        case .details: DetailsView(model: model)
        }
    }
}

extension EnvironmentValues {
    /// The bolus screens in the slim panel are the same ones, drawn closer.
    @Entry var isSlim = false
}

/// The settings and, from the slim panel, what the other has as tabs.
struct PanelMenu: View {
    @Bindable var model: MacModel

    var body: some View {
        Menu {
            if model.settings.isSlim {
                ForEach(MacModel.Tab.allCases.filter { $0 != model.tab }, id: \.self) { tab in
                    Button(model.title(tab)) { model.tab = tab }
                }
                Divider()
            }
            Toggle("Slim panel", isOn: Bindable(model.settings).isSlim)
            Button("Settings…") { model.showSettings() }
            Divider()
            Button("Quit faBolus") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Settings and more")
    }
}

/// Any alert, glucose and its last hours, what the pump has, and the bolus.
struct NowView: View {
    let model: MacModel
    private var client: RemoteClient { model.client }

    var body: some View {
        let alert = BolusWords.topAlert(client.alerts.items)
        let isRow = isLong || alert?.severity == .info
        let isCard = alert != nil && !isRow
        // The panel has one height: what an alert and the words about a bolus need, the chart gives first, then the
        // values and the link's own line while it has nothing wrong to say.
        let isBusy = client.canCancel || BolusWords.line(client) != nil || why != nil
        VStack(spacing: 12) {
            // One that only informs may stay for hours: a row, and the chart keeps its place.
            if let alert { TopAlert(model: model, alert: alert, isRow: isRow, isTight: isBusy) }
            GlucoseLine(client: client)
            if isLong || isCard || (alert != nil && isBusy) {
                Spacer(minLength: 0)
            } else {
                GlucoseChart(client: client, hours: 3, isSmall: true).frame(minHeight: 36, maxHeight: .infinity)
            }
            if alert == nil || !(isLong || client.canCancel || (isCard && (isBusy || !model.isLinked))) { stats }
            if !(alert != nil && (isCard || isLong) && model.isLinked) {
                HStack(spacing: 6) {
                    Circle().fill(model.isLinked ? AppTheme.inRange : .orange).frame(width: 7, height: 7)
                    Text(model.linkText).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if model.isPaired {
                BolusUnderWay(client: client)
                BolusButtons(model: model)
            } else {
                Button {
                    model.showSettings(.iPhone)
                } label: {
                    Text("Pair an iPhone…").font(.title3.weight(.semibold))
                }
                .buttonStyle(FilledButton(color: BolusColor.dose))
            }
        }
        .padding(16)
    }

    private var why: String? { BolusButtons.why(client).flatMap { $0 == model.linkText ? nil : $0 } }

    private var isLong: Bool { client.sent?.needsUser == true && (client.sent?.message?.count ?? 0) > 60 }

    private var stats: some View {
        let rows = DetailRow.rows([.iob, .reservoir, .battery], facts: client.facts, alerts: 0, appVersion: "")
        return HStack(spacing: 8) {
            ForEach(rows) { row in
                VStack(spacing: 2) {
                    Text(row.value).font(.callout.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(row.isOld ? .secondary : .primary)
                    Text(row.isOld ? "\(row.label) (old)" : row.label).font(.caption2).foregroundStyle(.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity).padding(.vertical, 7)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The reading, large, with its arrow and its age.
struct GlucoseLine: View {
    let client: RemoteClient
    var isSlim = false

    var body: some View {
        let now = client.now.date
        let content = MenuBarContent(
            [.glucose, .trend], snapshot: client.facts.snapshot(), now: now, ageBeside: true)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            ForEach(Array(content.pieces.enumerated()), id: \.offset) { index, piece in
                Text(piece.text)
                    .font(
                        .system(
                            size: index == 0 ? (isSlim ? 34 : 52) : (isSlim ? 22 : 30), weight: .semibold,
                            design: .rounded)
                    )
                    .foregroundStyle(color(piece.tone))
            }
            if !isSlim { Spacer(minLength: 8) }
            if let reading = client.status?.payload.glucose, let status = client.status {
                let age = MenuBarContent.age(
                    now.addingTimeInterval(-TimeInterval(status.age(reading, now: client.now))), now)
                if isSlim {
                    Text(reading.value.backup ? "\(age) ago · backup" : "\(age) ago").font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(age) ago").foregroundStyle(.primary)
                        Text(reading.value.backup ? "mg/dL · backup CGM" : "mg/dL").foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.5)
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
        case .plain, .alert, .bolus, .attention: return .primary
        }
    }
}

/// The way to a bolus from the panel's first screen, by what the client allows.
struct BolusButtons: View {
    enum Offered { case goOn, review, bolus, none }

    let model: MacModel
    var isSlim = false
    private var client: RemoteClient { model.client }

    static func offered(_ client: RemoteClient) -> Offered {
        // The phone asked about the dose just sent: going on fixes the same one to confirm again.
        if client.sent?.isConfirmable(client.now) == true { return .goOn }
        // One going already says so beside this, with its Cancel.
        if [.requestGoing, .phone(.bolusInProgress)].contains(client.startBlock) { return .none }
        return client.reviewOffered ? .review : .bolus
    }

    /// Why there can't be one now.
    static func why(_ client: RemoteClient) -> String? {
        guard offered(client) == .bolus else { return nil }
        return client.startBlock?.text(noPumpScreen: BolusWords.noPumpScreen(client))
    }

    var body: some View {
        let block = client.startBlock
        let offered = Self.offered(client)
        switch offered {
        case .none: EmptyView()
        case .goOn:
            HStack(spacing: 10) {
                Button("New bolus") { client.beginBolus() }
                    .buttonStyle(FilledButton(color: BolusColor.leave, isSlim: isSlim)).disabled(block != nil)
                Button {
                    client.goOn()
                } label: {
                    Text(client.sent?.requestedMilliunits.map { "Go on: \(formatUnits(Double($0) / 1000))" } ?? "Go on")
                        .fontWeight(.semibold)
                }
                .buttonStyle(FilledButton(color: BolusColor.go, isSlim: isSlim)).held(for: client.sent?.id)
            }
        case .review, .bolus:
            VStack(spacing: 6) {
                if !isSlim, let why = Self.why(client), why != model.linkText {
                    Text(why).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    if offered == .review { client.beginReview() } else { client.beginBolus() }
                } label: {
                    Text(offered == .review ? (isSlim ? "Review bolus" : "Review the last bolus") : "Bolus")
                        .font((isSlim ? Font.callout : .title3).weight(.semibold))
                }
                .buttonStyle(FilledButton(color: BolusColor.dose, isSlim: isSlim))
                .disabled(block != nil && offered != .review)
                // It takes the place of Cancel once a bolus ends.
                .held(for: client.sent?.id)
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
            AlertTitle(alert: alert)
            Text(alert.body).font(.callout).fixedSize(horizontal: false, vertical: true)
            if alert.actions.contains(.bolus), let block = client.startBlock {
                Text(block.text(noPumpScreen: BolusWords.noPumpScreen(client))).font(.caption)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                AlertNote(client: client, alert: alert)
                Spacer()
                AlertButtons(model: model, alert: alert)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }
}

/// The most serious alert, over the glucose, answered without leaving it. The rest are a click away on their tab.
struct TopAlert: View {
    let model: MacModel
    let alert: AlertItem
    var isSlim = false
    /// Its title and buttons alone, where there is no room for more.
    var isRow = false
    /// One line of its text, with a bolus to talk about under it.
    var isTight = false
    private var client: RemoteClient { model.client }

    var body: some View {
        VStack(alignment: .leading, spacing: isSlim ? 3 : 6) {
            if isRow {
                HStack {
                    Button {
                        model.tab = .alerts
                    } label: {
                        AlertTitle(alert: alert).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .buttonStyle(.plain).help(alert.body)
                    AlertNote(client: client, alert: alert)
                    Spacer(minLength: 4)
                    AlertButtons(model: model, alert: alert).fixedSize()
                }
            } else {
                AlertTitle(alert: alert).lineLimit(1)
                // Its whole text is on the Alerts tab.
                Text(alert.body).font(isSlim ? .caption : .callout).lineLimit(isSlim || isTight ? 1 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if client.alerts.notes[alert.id] != nil {
                        AlertNote(client: client, alert: alert)
                    } else {
                        let more = client.alerts.items.count - 1
                        Button(more > 0 ? "\(more) more" : "Details") { model.tab = .alerts }.buttonStyle(.link)
                    }
                    Spacer()
                    AlertButtons(model: model, alert: alert)
                }
            }
        }
        .padding(isSlim || isRow ? 7 : 10).frame(maxWidth: .infinity, alignment: .leading)
        .background(alert.severity.color.opacity(alert.severity == .info ? 0.08 : 0.16), in: .rect(cornerRadius: 8))
    }
}

private struct AlertTitle: View {
    let alert: AlertItem

    var body: some View {
        Label(alert.title, systemImage: alert.severity.symbol).font(.headline).foregroundStyle(alert.severity.color)
    }
}

/// What became of the last clear or answer.
private struct AlertNote: View {
    let client: RemoteClient
    let alert: AlertItem

    var body: some View {
        if let note = client.alerts.notes[alert.id] {
            Text(BolusWords.note(note, noPumpScreen: BolusWords.noPumpScreen(client)))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// What the phone offers on an alert.
private struct AlertButtons: View {
    let model: MacModel
    let alert: AlertItem
    private var client: RemoteClient { model.client }

    var body: some View {
        HStack {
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
        // Clearing one brings the next up in its place: a double-click must not clear that one unread.
        .held(for: client.alerts.items.map(\.id))
    }
}

extension SeverityToken {
    fileprivate var symbol: String {
        switch self {
        case .critical: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle"
        }
    }

    fileprivate var color: Color {
        switch self {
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
