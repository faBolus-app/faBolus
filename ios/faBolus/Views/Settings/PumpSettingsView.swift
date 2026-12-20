import PhoneApp
import SwiftUI
import faBolusCore

struct PumpSettingsView: View {
    @Bindable var model: AppModel
    @State private var showPairing = false
    @State private var confirmForget = false
    @State private var confirmForgetAgain = false
    @State private var forgetRefusal: String?
    @State private var pairRefusal: String?
    /// The warning about unpairing a pump that can't be reached is up.
    @State private var leaving = false

    var body: some View {
        Form {
            Section("Pump") {
                if let pairing = model.pairing {
                    LabeledContent("Model", value: pairing.model.displayName)
                    if let name = pairing.advertisedName { LabeledContent("Name", value: name) }
                    LabeledContent("Status", value: status)
                    if let api = model.pump.apiVersion?.value {
                        LabeledContent("API", value: "\(api.major).\(api.minor)")
                    }
                    if let failure = model.linkFailure {
                        Text(PumpMessages.text(failure, wording: model.pumpWording)).font(.footnote)
                            .foregroundStyle(.orange)
                    } else if let reason = model.lastDisconnect, model.pump.link != .connected {
                        Text(PumpMessages.text(reason)).font(.footnote).foregroundStyle(.secondary)
                    }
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
                } else {
                    Text("No pump paired.").foregroundStyle(.secondary)
                    Button("Connect a pump") { showPairing = true }
                }
            }
            if model.managesInsulin { InsulinSection(model: model) }
            if model.offersFindMyPump {
                Section {
                    Button(model.findMyPumpLocked ? FindMyPumpCopy.playing : FindMyPumpCopy.title) {
                        Task { await model.findMyPump() }
                    }
                    .disabled(model.findMyPumpLocked || model.findMyPumpSending || model.pump.link != .connected)
                    if let message = FindMyPumpCopy.message(model.findMyPumpResult) {
                        Text(message).font(.footnote).foregroundStyle(
                            model.findMyPumpResult == .accepted ? Color.secondary : Color.orange)
                    }
                } footer: {
                    Text(FindMyPumpCopy.description)
                }
            }
            Section {
                LabeledContent("History", value: historyText)
                Button("Sync history now") { Task { await model.syncHistory() } }.disabled(
                    model.pump.link != .connected)
            } footer: {
                Text("faBolus reads the pump's history every 15 minutes and keeps it on this phone.")
            }
        }
        .navigationTitle("Pump")
        .sheet(isPresented: $showPairing) { PairingSheet(model: model) { showPairing = false } }
        .confirmationDialog(
            model.pumpWording.forgetTitle(name: model.pairing?.advertisedName), isPresented: $confirmForget,
            titleVisibility: .visible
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
        // A pump with no screen is asked about twice, as Tandem's Mobi app asks.
        .confirmationDialog(
            model.pumpWording.forgetSecondQuestion?.title ?? "", isPresented: $confirmForgetAgain,
            titleVisibility: .visible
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
        .confirmationDialog(PumpWording.unreachableBolusTitle, isPresented: $leaving, titleVisibility: .visible) {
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

    private var status: String {
        switch model.pump.link {
        case .connected: return "Connected"
        case .authenticating: return "Authenticating"
        case .connecting: return "Connecting"
        case .scanning: return "Searching"
        case .disconnected: return "Disconnected"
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
