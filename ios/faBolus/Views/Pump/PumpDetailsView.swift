import PhoneApp
import SwiftUI
import faBolusCore

/// Pump › Pump details: which pump it is, its clock and software, the history sync, and pairing.
struct PumpDetailsView: View {
    @Bindable var model: AppModel
    @State private var showPairing = false
    @State private var confirmForget = false
    @State private var confirmForgetAgain = false
    @State private var forgetRefusal: String?
    @State private var pairRefusal: String?
    @Environment(\.timeZone) private var timeZone
    /// The warning about unpairing a pump that can't be reached is up.
    @State private var leaving = false

    var body: some View {
        Form {
            if let pairing = model.pairing {
                Section {
                    LabeledContent("Model", value: pairing.model.displayName)
                    if let name = pairing.advertisedName { LabeledContent("Name", value: name) }
                    LabeledContent("Status", value: model.linkText)
                    if model.showsPumpStateCard {
                        LabeledContent(
                            "Pump time & date",
                            value: model.pumpDisplay(now: model.now).pumpClock(in: timeZone) ?? PumpDisplay.unknown)
                    }
                    if model.offersPumpInfo {
                        NavigationLink("Serial number & software") { PumpInfoView(model: model) }
                    } else if let api = model.pump.apiVersion?.value {
                        // A pump with that page shows its API version there; any other keeps it here.
                        LabeledContent("API version", value: "\(api.major).\(api.minor)")
                    }
                }
                Section {
                    LabeledContent("Pump history", value: historyText)
                    Button("Sync history now") { Task { await model.syncHistory() } }
                        .disabled(model.pump.link != .connected)
                } footer: {
                    Text("While connected, faBolus checks for new history every minute.")
                }
            }
            if model.watchHasPump { PumpHolderSection(model: model) }
            Section {
                if model.pairing == nil {
                    Button("Connect a pump") { showPairing = true }
                } else if !model.watchHasPump {
                    // Looking for pumps closes a link that is up; the pump picked is checked in the sheet, where the
                    // paired pump itself (a new code) is never held.
                    Button("Pair a different pump or new code") {
                        Task {
                            if let refusal = await model.pairingScanBlock() {
                                pairRefusal = refusal
                            } else {
                                showPairing = true
                            }
                        }
                    }
                    Button(model.pumpWording.forgetButton, role: .destructive) { confirmForget = true }
                }
            }
        }
        .navigationTitle("Pump details")
        .sheet(isPresented: $showPairing) { PairingSheet(model: model) { showPairing = false } }
        .alert(
            model.pumpWording.forgetTitle(name: model.pairing?.advertisedName), isPresented: $confirmForget
        ) {
            Button(model.pumpWording.forgetConfirm, role: .destructive) {
                if model.pumpWording.forgetSecondQuestion != nil {
                    confirmForgetAgain = true
                } else {
                    Task { await forget() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            // A Mobi's charging-pad warning is in this first question, before anything can unpair it, and again in
            // the second.
            Text(model.forgetMessage)
        }
        // A pump with no screen is asked about twice.
        .alert(
            model.pumpWording.forgetSecondQuestion?.title ?? "", isPresented: $confirmForgetAgain
        ) {
            Button(model.pumpWording.forgetSecondQuestion?.confirm ?? "", role: .destructive) {
                Task { await forget() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.forgetSecondMessage ?? "")
        }
        .alert(
            "Not unpaired", isPresented: Binding(get: { forgetRefusal != nil }, set: { if !$0 { forgetRefusal = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(forgetRefusal ?? "")
        }
        .alert(
            "Not now", isPresented: Binding(get: { pairRefusal != nil }, set: { if !$0 { pairRefusal = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(pairRefusal ?? "")
        }
        .alert(PumpWording.unreachableBolusTitle, isPresented: $leaving) {
            Button(PumpWording.unpairAnyway, role: .destructive) {
                Task {
                    forgetRefusal = await model.forgetPump(leavingUnsettledBolus: true, chargingPadWarned: true)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(PumpWording.unreachableBolusBody)
        }
    }

    /// Unpairs, or warns first when the pump can't be reached with a bolus on it unsettled. Only reached from the
    /// unpair question, which showed the charging-pad warning (`forgetMessage`).
    private func forget() async {
        if await model.leavePumpBlock() == .bolusOnUnreachablePump {
            leaving = true
        } else {
            forgetRefusal = await model.forgetPump(chargingPadWarned: true)
        }
    }

    private var historyText: String {
        switch model.historySync {
        case .idle(let last):
            // The model's clock, as the dashboard's ages use, not the system's: the screen's snapshots set it.
            return last.map { "Synced \(model.pumpDisplay(now: model.now).age($0))" } ?? "Not synced yet"
        case .syncing: return "Syncing…"
        case .paused: return "Paused"
        case .error(let message): return message
        }
    }
}
