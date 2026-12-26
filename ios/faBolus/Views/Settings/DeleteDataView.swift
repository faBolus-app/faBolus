import PhoneApp
import SwiftUI
import faBolusCore

/// Deleting what faBolus keeps on this phone. A delete is refused while a
/// bolus is in progress or its outcome is unknown; the bolus record itself is never deleted, because it's what
/// keeps an unknown outcome blocking.
struct DeleteDataView: View {
    @Bindable var model: AppModel
    @State private var confirmErase = false
    @State private var confirmReset = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Button("Delete history on this phone", role: .destructive) { confirmErase = true }
            } footer: {
                Text(
                    "Glucose, boluses, carbs, pump events and the copy of the pump’s log. Keeps the pairing, the CGM account and the pump’s own "
                        + "history." + sentStays)
            }
            Section {
                Button("Forget the pump and delete data", role: .destructive) { confirmReset = true }
            } footer: {
                Text(
                    "Also removes the Dexcom Share account"
                        + (model.nightscout.connection == nil ? "" : " and the Nightscout connection")
                        + ", and turns automatic backup off. Keeps your settings and the backups already saved. "
                        + model.pumpWording.pairingAgain)
            }
            if let message { Section { Text(message).font(.footnote) } }
        }
        .navigationTitle("Delete data")
        .alert("Delete history on this phone?", isPresented: $confirmErase) {
            Button("Delete history", role: .destructive) {
                Task { message = text(await model.eraseHistory(), "History deleted.") }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Forget the pump and delete data?", isPresented: $confirmReset) {
            Button("Forget and delete", role: .destructive) {
                Task {
                    message = text(
                        await model.fullReset(chargingPadWarned: true), "Done: history deleted, pump forgotten.")
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            // A reset forgets the pump: a Mobi's charging-pad warning comes before it. A t:slim's question is as
            // it was.
            if let warning = model.unpairWarning { Text(warning) }
        }
    }

    private var sentStays: String {
        model.nightscout.connection == nil ? "" : " What was sent to Nightscout stays there."
    }

    private func text(_ result: AppModel.EraseResult, _ done: String) -> String {
        switch result {
        case .erased: return done
        case .refused(let why): return why
        }
    }
}
