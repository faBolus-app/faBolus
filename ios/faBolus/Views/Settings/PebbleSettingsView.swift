import PebbleLink
import PebbleTransport
import PhoneApp
import SwiftUI

/// The paired Pebble: choosing and pairing one, its link, and what it may do.
struct PebbleSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.pebbleRemote) private var pebble
    @State private var pairing = false
    @State private var confirmForget = false
    @State private var confirmBolus = false

    private var settings: AppSettings { model.settings }

    var body: some View {
        Form {
            Section {
                if let pebble, let name = pebble.watchName {
                    LabeledContent("Watch", value: name)
                    LabeledContent("Link", value: Self.words(pebble.status))
                    Button(pebble.isPaired ? "Pair again" : "Pair") { pairing = true }
                    Button("Forget this Pebble", role: .destructive) { confirmForget = true }
                    if !pairing, case .failed(let why) = pebble.pairing {
                        Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                } else {
                    Button("Pair a Pebble") { pairing = true }.disabled(pebble == nil)
                }
            } header: {
                Text("Pebble")
            } footer: {
                Text(
                    "For a Pebble that runs faBolus's own firmware. It talks to this iPhone over Bluetooth, encrypted, beside the Pebble app. It talks to the pump itself only while it has the pump, which you decide. Its screens and chart are the ones on the Watch page."
                )
            }
            if pebble?.isPaired == true {
                PebbleBolusSection(settings: settings) { confirmBolus = true }
            }
            if model.watchCanHoldPump || model.watchHasPump { PumpHolderSection(model: model) }
        }
        .navigationTitle("Pebble")
        .sheet(isPresented: $pairing) { if let pebble { PebblePairingSheet(pebble: pebble) } }
        .confirmationDialog("Forget this Pebble?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { pebble?.forget() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "It stops getting anything from faBolus until you pair it again. The Pebble app keeps its own pairing.")
        }
        .confirmationDialog("Allow bolusing from the Pebble?", isPresented: $confirmBolus, titleVisibility: .visible) {
            Button("Allow bolusing") { settings.pebbleBolusEnabled = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This lets you deliver real insulin from your Pebble. faBolus can't tell whether the watch is on your wrist, so anyone holding it while your iPhone is near could bolus. Every bolus still needs your confirmation on the watch. You can turn this off any time."
            )
        }
    }

    static func words(_ status: PebbleWatch.Status) -> String {
        switch status {
        case .noWatch: return "No Pebble chosen"
        case .bluetoothOff: return "Bluetooth is off"
        case .bluetoothNotAllowed: return "faBolus isn't allowed to use Bluetooth"
        case .away: return "Not connected"
        case .noFaBolus: return "The watch doesn't have faBolus's firmware"
        case .notPaired: return "Not paired"
        case .otherVersion: return "The watch has another version of faBolus"
        case .connecting: return "Connecting"
        case .ready: return "Connected"
        }
    }
}

/// Whether the paired Pebble may bolus: off until the user allows it, for this pairing alone.
struct PebbleBolusSection: View {
    @Bindable var settings: AppSettings
    /// Turning it on is asked about first.
    let ask: () -> Void

    var body: some View {
        Section {
            Text(summary).font(.subheadline).foregroundStyle(.secondary)
            Toggle(
                "Allow bolusing from the Pebble",
                isOn: Binding(
                    get: { settings.pebbleBolusEnabled },
                    set: { on in if on { ask() } else { settings.pebbleBolusEnabled = false } }))
            if settings.pebbleBolusEnabled { RemoteBolusLimitRows(settings: settings) }
        } header: {
            Text("Bolusing")
        } footer: {
            Text(
                "Off until you allow it, and every Pebble bolus needs Up, Down and Select pressed in order on the watch. Pairing again turns it off. The size limit applies to every remote, and the pump's own limits always apply."
            )
        }
    }

    private var summary: String {
        if settings.pebblePaused { return "The Pebble is off in faBolus. Turn it on under Watch to use it." }
        if settings.remotesReadOnly { return "The Pebble can view, not bolus." }
        if !settings.pebbleBolusEnabled { return "Bolusing from the Pebble is off." }
        if let limit = settings.remoteBolusLimitUnits {
            return "The Pebble can bolus, up to \(unitsText(limit)) a dose."
        }
        return "The Pebble can bolus."
    }
}

/// Choosing the watch, then typing the code it shows. Closing it stops a pairing under way.
struct PebblePairingSheet: View {
    let pebble: PebbleRemote
    @Environment(\.dismiss) private var dismiss
    @State private var found: [FoundWatch] = []
    @State private var code = ""
    /// Tried here: a pairing that ends well closes the sheet.
    @State private var tried = false

    var body: some View {
        NavigationStack {
            PebblePairingSteps(
                chosen: pebble.watchID, status: pebble.status, pairing: pebble.pairing, found: found,
                code: $code, choose: pebble.choose, pair: pair
            )
            .navigationTitle("Pair a Pebble")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task {
            while !Task.isCancelled {
                found = pebble.watches()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: pebble.pairing) { _, now in if tried, now == nil, pebble.isPaired { dismiss() } }
        .onDisappear { pebble.endPairing() }
    }

    private func pair() {
        tried = true
        pebble.pair(code: code)
        // The watch takes each code once.
        code = ""
    }
}

/// What the sheet shows at each step.
struct PebblePairingSteps: View {
    /// The chosen watch.
    let chosen: UUID?
    let status: PebbleWatch.Status
    let pairing: PebbleRemote.Pairing?
    let found: [FoundWatch]
    @Binding var code: String
    let choose: (FoundWatch) -> Void
    let pair: () -> Void

    var body: some View {
        Form {
            Section {
                ForEach(found) { watch in
                    Button {
                        choose(watch)
                    } label: {
                        LabeledContent(watch.name ?? "Pebble") {
                            if watch.id == chosen { Image(systemName: "checkmark") }
                        }
                    }
                }
                if found.isEmpty {
                    Label("No Pebble with faBolus's firmware is connected", systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("1. Your watch")
            } footer: {
                Text("Connect the watch in the Pebble app first.")
            }
            if chosen != nil {
                Section {
                    TextField("6-digit code", text: $code)
                        .keyboardType(.numberPad)
                        .font(.title2.monospacedDigit())
                        .onChange(of: code) { _, new in code = PebbleRemote.code(from: new) }
                    Button("Pair") { pair() }.disabled(code.count != 6 || pairing == .trying)
                    switch pairing {
                    case .trying: ProgressView("Pairing")
                    case .failed(let why): Label(why, systemImage: "xmark.octagon").foregroundStyle(.red)
                    case nil: EmptyView()
                    }
                } header: {
                    Text("2. The code on the watch")
                } footer: {
                    Text(footer)
                }
            }
        }
    }

    private var footer: String {
        switch status {
        case .bluetoothOff, .bluetoothNotAllowed, .noFaBolus, .otherVersion, .away:
            return PebbleSettingsView.words(status) + "."
        default:
            return
                "On the watch, open faBolus and press Select to get a code. If the watch is paired already, go to its Details page and hold Select."
        }
    }
}

extension EnvironmentValues {
    @Entry var pebbleRemote: PebbleRemote?
}
