import PebbleLink
import PebbleTransport
import PhoneApp
import SwiftUI

/// Everything for the Pebble: its link, what it may do, who has the pump, the faBolus app on it, and pairing one.
struct PebbleSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.pebbleRemote) private var pebble
    @Environment(\.watchSetup) private var garmin
    @State private var pairing = false
    @State private var confirmForget = false

    private var settings: AppSettings { model.settings }

    var body: some View {
        Form {
            Section {
                if let pebble, let name = pebble.watchName {
                    LabeledContent(name, value: Self.words(pebble.status))
                    if pebble.isPaired {
                        PageRow(
                            "Can it bolus?", .whereToBolus,
                            value: model.mayBolusText(settings.pebbleBolusEnabled, paused: settings.pebblePaused))
                        Toggle("Use it with faBolus", isOn: settings.uses(\.pebblePaused))
                    }
                    if !pairing, case .failed(let why) = pebble.pairing {
                        Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                } else {
                    Button("Pair a Pebble") { pairing = true }.disabled(pebble == nil)
                }
            } footer: {
                Text(
                    pebble?.isPaired == true
                        ? WatchAppSection.unused
                        : "For a Pebble that runs faBolus’s own firmware. Connect it in the Pebble app first.")
            }
            if model.watchCanHoldPump || model.watchHasPump { PumpHolderSection(model: model) }
            WatchAppSection(settings: settings, shared: garmin?.deviceName == nil ? nil : "The Garmin uses these too.")
            if let pebble, pebble.watchName != nil {
                Section {
                    Button(pebble.isPaired ? "Pair again" : "Pair") { pairing = true }
                    Button("Forget this Pebble", role: .destructive) { confirmForget = true }
                }
            }
        }
        .navigationTitle("Pebble")
        .sheet(isPresented: $pairing) { if let pebble { PebblePairingSheet(pebble: pebble) } }
        .alert("Forget this Pebble?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { pebble?.forget() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "It stops getting anything from faBolus until you pair it again. The Pebble app keeps its own pairing.")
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
