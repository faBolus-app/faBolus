import PhoneApp
import SwiftUI
import faBolusCore

/// The fill's two modals: the pump's prime-limit pause and an incomplete tubing fill, each acknowledged on the phone
/// by its OK. One the pump doesn't take says so and comes back.
struct FillAlertModal: ViewModifier {
    @Bindable var model: AppModel
    let active: Bool
    @State private var acknowledging = false
    @State private var failed = false

    func body(content: Content) -> some View {
        let alert = model.fillAlert
        content
            .safeAreaInset(edge: .bottom) {
                if failed { Text(PumpTherapyCopy.fillAlertKept).font(.footnote).foregroundStyle(.orange).padding() }
            }
            .alert(
                alert.flatMap(FillAlert.init)?.title ?? "",
                isPresented: Binding(get: { active && alert != nil && !acknowledging }, set: { _ in }),
                presenting: alert
            ) { shown in
                Button("OK") { acknowledge(shown) }
            } message: { shown in
                Text(FillAlert(shown)?.message ?? "")
            }
    }

    private func acknowledge(_ alert: PumpAlert) {
        acknowledging = true
        failed = false
        Task {
            failed = !(await model.acknowledgeFillAlert(alert))
            acknowledging = false
        }
    }
}
