import PhoneApp
import SwiftUI

/// A Cancel for each bolus that may still run, on Home and on the Bolus screen: the same buttons, sending the same
/// cancel, wherever the user is when they want it stopped.
struct BolusCancelButtons: View {
    @Bindable var model: AppModel
    @State private var cancelMessage: String?
    /// Counts cancel taps, so only the latest tap's answer and timer change the message.
    @State private var cancelTaps = 0
    /// The bolus the last cancel tap named, when it named one.
    @State private var cancellingBolusId: Int?
    /// The bolus the last cancel went to, as the session named it.
    @State private var cancelTarget: Int?

    /// - Parameter cancelMessage: what the cancel line says at first (the snapshot of a cancel waiting).
    init(model: AppModel, cancelMessage: String? = nil) {
        _model = Bindable(wrappedValue: model)
        _cancelMessage = State(initialValue: cancelMessage)
    }

    /// Something to show: a bolus to cancel, or how the last cancel went.
    static func shows(_ model: AppModel) -> Bool { model.offersBolusCancel || model.cancellableBoluses.count > 1 }

    var body: some View {
        if model.cancellableBoluses.count > 1 {
            // Two boluses at once (one all now during an extended bolus's later part): each has its own cancel, named for
            // the bolus it stops, and goes to that bolus's ID only.
            ForEach(model.cancellableBoluses) { bolus in
                button(
                    cancelInHand && cancellingBolusId == bolus.bolusId ? "Cancelling…" : bolus.cancelLabel,
                    bolusId: bolus.bolusId)
            }
        } else if model.offersBolusCancel {
            // While the cancel waits for the pump's answer the button says so; pressing it sends again. With one bolus on
            // record that may still run, it goes to that bolus only, named when it is an extended one.
            let sole = model.cancellableBoluses.count == 1 ? model.cancellableBoluses.first : nil
            button(cancelInHand ? "Cancelling…" : Self.soleTitle(sole), bolusId: sole?.bolusId)
        }
        if let cancelMessage { Text(cancelMessage).font(.footnote).foregroundStyle(.secondary) }
    }

    /// The single cancel's title: an extended bolus by name, anything else plainly.
    static func soleTitle(_ sole: AppModel.CancellableBolus?) -> String {
        guard let sole, case .extended = sole.shape else { return "Cancel bolus" }
        return sole.cancelLabel
    }

    /// `bolusId` names the one bolus the button stops, or `nil` for the bolus in progress. A tap that names none while an
    /// earlier tap's cancel is still in hand goes to the bolus that one named, so a second press never stops another bolus.
    private func button(_ title: String, bolusId: Int?) -> some View {
        Button(role: .destructive) {
            cancelTaps += 1
            let tap = cancelTaps
            let target = bolusId ?? (cancelInHand ? cancelTarget : nil)
            // Never a finished cancel's bolus: this tap's, until its attempt names the one it went to.
            cancelTarget = target
            cancellingBolusId = target
            cancelMessage = PumpMessages.cancelSent
            Task {
                let attempt = await model.cancelBolus(onlyIf: target)
                // A newer tap made while this one went to the pump goes to the bolus this one named.
                if let named = attempt.bolusId, cancelTarget == nil || cancelTarget == target { cancelTarget = named }
                if tap == cancelTaps { cancelMessage = PumpMessages.text(attempt.result, wording: model.pumpWording) }
            }
            Task {
                try? await Task.sleep(for: PumpMessages.cancelSlowAfter)
                if tap == cancelTaps, cancelMessage == PumpMessages.cancelSent {
                    cancelMessage = model.pumpWording.cancelSlow
                }
            }
        } label: {
            // Whole at any text size: the icon goes first, then the words break between lines, never inside one.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Image(systemName: "stop.fill")
                    Text(title)
                }
                .lineLimit(1).fixedSize()
                Text(title).lineLimit(1).fixedSize()
                Text(title).multilineTextAlignment(.center)
            }
            // Said outright: a form draws a destructive button's words in red, unseen on this red.
            .foregroundStyle(.white).font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).tint(.red)
    }

    /// A cancel was tapped and the pump hasn't answered it yet.
    private var cancelInHand: Bool {
        cancelMessage == PumpMessages.cancelSent || cancelMessage == model.pumpWording.cancelSlow
    }
}
