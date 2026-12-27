import RemoteClient
import RemoteContent
import SwiftUI
import WatchContent
import faBolusDesign

/// A request that ended in something to read or answer, or that couldn't be sent.
struct RequestView: View {
    let flow: WatchFlow
    let sent: SentBolus

    var body: some View {
        let result = BolusWords.result(sent, flow.client.facts, noPumpScreen: BolusWords.noPumpScreen(flow.client))
        CoverFrame(title: "Bolus", close: { flow.closeRequest() }) {
            ScrollView {
                VStack(spacing: 8) {
                    Text(WatchWords.headline(sent, flow.client.now)).font(.headline)
                        .foregroundStyle(flow.offersGoOn ? .yellow : result.tone.color)
                    if flow.cantConfirm {
                        Text("It can't be confirmed any more. Start over.").font(.caption)
                    } else if let detail = result.detail {
                        Text(detail).font(.caption)
                    }
                    if flow.offersGoOn {
                        WideButton(
                            sent.requestedMilliunits.map { "Go on: \(WatchWords.units($0))" } ?? "Go on",
                            fill: .green.opacity(0.7)
                        ) { flow.confirmAgain() }
                    } else if flow.client.canCancel {
                        WideButton("Cancel bolus", fill: .red) { flow.pressCancel() }
                    }
                }
                .multilineTextAlignment(.center)
            }
        }
    }
}

/// A bolus whose outcome is unknown, on a pump with no screen: what was sent beside what the pump reports, read just now.
struct ReviewView: View {
    let flow: WatchFlow
    let review: OutcomeReview

    var body: some View {
        CoverFrame(title: "Review", close: { flow.closeReview() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if case .shown(let shown) = review.stage {
                        ForEach(BolusWords.review(shown, flow.client.facts), id: \.self) { Text($0.withUnitsKept) }
                        if !review.canClear(flow.client.facts) {
                            Text("Read too long ago to clear").foregroundStyle(.yellow)
                        }
                    } else if let text = WatchWords.review(review.stage) {
                        Text(text)
                    }
                    if let button = flow.reviewButton {
                        WideButton(button.label, fill: fill(button)) { flow.pressReview() }
                    }
                }
                .font(.caption).padding(.horizontal, 6)
            }
        }
    }

    private func fill(_ button: WatchFlow.ReviewButton) -> Color {
        switch button {
        case .clear: return AppTheme.veryHigh
        case .readAgain: return AppTheme.insulin
        case .cancelBolus: return .red
        }
    }
}
