import RemoteClient
import RemoteContent
import RemoteProtocol
import SwiftUI
import WatchContent

/// Every alert the phone lists, each on a row of its own.
struct AlertsView: View {
    let flow: WatchFlow

    var body: some View {
        let client = flow.client
        if client.alerts.items.isEmpty {
            // Before the phone has answered there is nothing to say about alerts.
            if client.status?.isKept == false {
                Text("No alerts").foregroundStyle(.green)
            } else {
                Text("Waiting for iPhone").foregroundStyle(.secondary)
            }
        } else {
            List(client.alerts.items, id: \.id) { alert in
                Button {
                    flow.open(alert)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alert.title).font(.headline).foregroundStyle(alert.severity.color)
                        if let note = client.alerts.notes[alert.id] {
                            Text(BolusWords.note(note, noPumpScreen: BolusWords.noPumpScreen(client)))
                                .font(.caption2).foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
    }
}

/// One alert. Only its button clears it, so a tap beside it does nothing.
struct AlertCardView: View {
    let flow: WatchFlow
    let card: AlertCard

    var body: some View {
        let offer = flow.offer(card)
        CoverFrame(
            title: "", close: offer.mustAnswer ? nil : { flow.closeCard() },
            closeLabel: offer.dismisses ? "Dismiss" : "Close"
        ) {
            VStack(spacing: 6) {
                ScrollView {
                    VStack(spacing: 6) {
                        Text(card.alert.title).font(.headline)
                            .foregroundStyle(offer.isGone ? Color.secondary : card.alert.severity.color)
                        if offer.isGone {
                            Text("Cleared").foregroundStyle(.green)
                        } else {
                            Text(card.alert.body).font(.caption)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                }
                if offer.bolus {
                    WideButton("Bolus") { flow.pressCard() }
                } else if offer.clear || offer.acknowledge {
                    WideButton("Clear", fill: Color(white: 0.3)) { flow.pressCard() }
                }
            }
        }
    }
}

extension SeverityToken {
    var color: Color {
        switch self {
        case .critical: return .red
        case .warning: return .yellow
        case .info: return .white
        }
    }
}
