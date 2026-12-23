import MacContent
import RemoteClient
import RemoteProtocol
import SwiftUI
import faBolusCore
import faBolusDesign

/// The panel at its smallest: glucose over its chart, what the pump has, and the bolus. The rest of the panel's tabs
/// are a click away in its menu. An alert goes under it, so the buttons stay where they are when one comes.
struct SlimView: View {
    static let height: CGFloat = 152
    static let alertHeight: CGFloat = 84
    let model: MacModel
    private var client: RemoteClient { model.client }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                top
                middle.frame(maxWidth: .infinity, maxHeight: .infinity)
                // The longest words need its room too.
                if (message?.count ?? 0) <= 110 { values }
                bottom.frame(height: 30)
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(height: Self.height)
            if let alert = BolusWords.topAlert(client.alerts.items) {
                TopAlert(model: model, alert: alert, isSlim: true)
                    .padding(.horizontal, 10).padding(.bottom, 10).frame(height: Self.alertHeight, alignment: .top)
            }
        }
    }

    private var top: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            GlucoseLine(client: client, isSlim: true)
            Spacer(minLength: 0)
            value(.reservoir, "Reservoir", nil).font(.callout.weight(.semibold))
            PanelMenu(model: model)
        }
        .frame(height: 34)
    }

    /// What has to be read about a bolus takes the chart's place.
    @ViewBuilder private var middle: some View {
        if let message {
            Text(message).font(.caption.weight(.medium)).foregroundStyle(messageColor).multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        } else {
            GlucoseChart(client: client, hours: model.settings.chartHours, isSmall: true, hasAxes: false)
        }
    }

    private var values: some View {
        HStack(spacing: 14) {
            value(.iob, "Active insulin", "drop.fill")
            value(.battery, "Pump battery", "battery.75percent")
            value(.lastBolus, "Last bolus", "syringe.fill")
            Spacer(minLength: 0)
        }
        .font(.caption.weight(.medium))
    }

    /// As in the menu bar: one past its time is "--".
    private func value(_ value: MenuBarValue, _ name: String, _ symbol: String?) -> some View {
        let piece = MenuBarContent([value], snapshot: client.facts.snapshot(), now: client.now.date).pieces[0]
        return HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(piece.text).monospacedDigit()
        }
        .lineLimit(1).foregroundStyle(piece.tone == .old ? .secondary : .primary).help(name)
        .accessibilityElement(children: .ignore).accessibilityLabel(piece.spoken)
    }

    private var bottom: some View {
        HStack(spacing: 8) {
            if !isCrowded {
                status.frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    model.settings.nextChartHours()
                } label: {
                    Label("\(model.settings.chartHours) h", systemImage: "chart.xyaxis.line").font(.caption)
                }
                .buttonStyle(.bordered).controlSize(.regular).help("Hours on the chart")
                .accessibilityLabel("Chart: \(model.settings.chartHours) hours")
            }
            if model.isPaired {
                if client.canCancel { CancelButton(client: client).frame(maxWidth: isCrowded ? .infinity : 104) }
                BolusButtons(model: model, isSlim: true).frame(maxWidth: isCrowded ? .infinity : 96)
            } else {
                Button("Pair an iPhone…") { model.showSettings(.iPhone) }
                    .buttonStyle(FilledButton(color: BolusColor.dose, isSlim: true)).frame(maxWidth: 130)
            }
        }
    }

    /// Two buttons about a bolus take the whole row.
    private var isCrowded: Bool {
        let buttons = BolusButtons.offered(client)
        return buttons == .goOn || (client.canCancel && buttons != .none)
    }

    /// What the bolus is doing, why there can't be one, or how the link is.
    private var status: some View {
        let line = message == nil ? said : nil
        let why = BolusButtons.why(client)
        return HStack(spacing: 5) {
            if line == nil {
                Circle().fill(model.isLinked ? AppTheme.inRange : .orange).frame(width: 7, height: 7)
            }
            Text(line ?? why ?? model.linkText).font(.caption).lineLimit(2).minimumScaleFactor(0.7)
                .foregroundStyle(line == nil ? .secondary : messageColor)
        }
        .help(line ?? why ?? model.linkText)
        .accessibilityElement(children: .combine)
    }

    /// How its cancel is doing and what the bolus is doing, and with no room for `status`, what that would say. The
    /// cancel is first: that it didn't work must never be the part cut short.
    private var said: String? {
        let status = isCrowded ? BolusButtons.why(client) ?? (model.isLinked ? nil : model.linkText) : nil
        let parts = [BolusWords.cancelNote(client), BolusWords.line(client)?.text, status].compactMap { $0 }
        return parts.isEmpty ? nil : parts.reduce("") { $0 + ($0.isEmpty ? "" : $0.last == "." ? " " : " · ") + $1 }
    }

    /// The same, when it is too long for the bottom row or has no room there.
    private var message: String? { said.flatMap { $0.count > 34 || isCrowded ? $0 : nil } }

    private var messageColor: Color {
        BolusWords.cancelNote(client) == nil ? BolusWords.line(client)?.tone.color ?? .orange : .orange
    }
}

/// A tab of the panel in the slim one, with the way back.
struct SlimPage<Content: View>: View {
    let model: MacModel
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    model.tab = .now
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
                PanelMenu(model: model)
            }
            .overlay { Text(model.tab.rawValue).font(.headline) }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
