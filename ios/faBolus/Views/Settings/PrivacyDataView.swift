import PhoneApp
import SwiftUI
import faBolusCore

/// Safety & privacy: read-only mode, then deleting what faBolus keeps on this phone. A delete is refused while a
/// bolus is in progress or its outcome is unknown; the bolus record itself is never deleted, because it's what
/// keeps an unknown outcome blocking.
struct PrivacyDataView: View {
    @Bindable var model: AppModel
    @State private var confirmErase = false
    @State private var confirmReset = false
    @State private var message: String?

    var body: some View {
        Form {
            ReadOnlyModeSection(settings: model.settings)
            Section {
                Button("Delete history on this phone", role: .destructive) { confirmErase = true }
            } header: {
                Text("Data on this phone")
            } footer: {
                Text(
                    "Deletes the glucose, bolus and carb history and the logbook. The pump pairing, the CGM account "
                        + "and the pump's own history are kept.")
            }
            Section {
                Button("Full reset", role: .destructive) { confirmReset = true }
            } footer: {
                Text(
                    "Deletes the history, forgets the pump and removes the Dexcom Share account; your settings are "
                        + "kept. " + model.pumpWording.pairingAgain)
            }
            if let message { Section { Text(message).font(.footnote) } }
        }
        .navigationTitle("Safety & privacy")
        .confirmationDialog("Delete history on this phone?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Delete history", role: .destructive) {
                Task { message = text(await model.eraseHistory(), "History deleted.") }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Full reset?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset and forget the pump", role: .destructive) {
                Task {
                    message = text(
                        await model.fullReset(chargingPadWarned: true), "Reset done: history deleted, pump forgotten.")
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            // A reset forgets the pump: a Mobi's charging-pad warning comes before it. A t:slim's question is as
            // it was.
            if let warning = model.unpairWarning { Text(warning) }
        }
    }

    private func text(_ result: AppModel.EraseResult, _ done: String) -> String {
        switch result {
        case .erased: return done
        case .refused(let why): return why
        }
    }
}
