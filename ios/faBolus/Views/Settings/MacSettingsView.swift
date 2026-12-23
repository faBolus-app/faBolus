import MacCentral
import PeerLink
import PhoneApp
import SwiftUI
import UIKit

/// The paired Mac: pairing one, its link, and what it may do.
struct MacSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.macCentral) private var mac
    @State private var pairing = false
    @State private var confirmForget = false
    @State private var confirmBolus = false

    private var settings: AppSettings { model.settings }

    var body: some View {
        Form {
            Section {
                if let mac, let peer = mac.peer {
                    LabeledContent("Mac", value: peer.peerName)
                    LabeledContent("Link", value: mac.bluetoothProblem ?? model.macLinkText)
                    Button("Pair another Mac") { pairing = true }
                    Button("Forget this Mac", role: .destructive) { confirmForget = true }
                } else {
                    Button("Pair a Mac") { pairing = true }.disabled(mac == nil)
                }
            } header: {
                Text("Mac")
            } footer: {
                Text(
                    "The faBolus app in your Mac's menu bar shows what your iPhone knows. It talks to this iPhone over Bluetooth, encrypted, within about a room. It never talks to the pump."
                )
            }
            if mac?.peer != nil {
                MacBolusSection(settings: settings) { confirmBolus = true }
                RemotesViewOnlySection(settings: settings)
            }
        }
        .navigationTitle("Mac")
        .sheet(isPresented: $pairing) { if let mac { MacPairingSheet(mac: mac) } }
        .confirmationDialog("Forget this Mac?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { mac?.forget() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It stops getting anything from this iPhone until you pair it again.")
        }
        .confirmationDialog("Allow bolusing from the Mac?", isPresented: $confirmBolus, titleVisibility: .visible) {
            Button("Allow bolusing") { settings.macBolusEnabled = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This lets you deliver real insulin from your Mac. Anyone at your Mac while it's unlocked and your iPhone is near could bolus: it asks for 1 → 2 → 3, not a password or Touch ID. Lock your Mac when you leave it. You can turn this off any time."
            )
        }
    }
}

/// Whether the paired Mac may bolus: off until the user allows it, for this Mac alone.
struct MacBolusSection: View {
    @Bindable var settings: AppSettings
    /// Turning it on is asked about first.
    let ask: () -> Void

    var body: some View {
        Section {
            Text(summary).font(.subheadline).foregroundStyle(.secondary)
            Toggle(
                "Allow bolusing from the Mac",
                isOn: Binding(
                    get: { settings.macBolusEnabled },
                    set: { on in if on { ask() } else { settings.macBolusEnabled = false } }))
            if settings.macBolusEnabled { RemoteBolusLimitRows(settings: settings) }
        } header: {
            Text("Bolusing")
        } footer: {
            Text(
                "Off until you allow it, and every Mac bolus needs the 1 → 2 → 3 confirm on the Mac. Pairing another Mac turns it off. The size limit applies to the watch and the Live Activity too, and the pump's own limits always apply."
            )
        }
    }

    private var summary: String {
        if settings.remotesReadOnly { return "The Mac can view, not bolus." }
        if !settings.macBolusEnabled { return "Bolusing from the Mac is off." }
        if let limit = settings.remoteBolusLimitUnits { return "The Mac can bolus, up to \(unitsText(limit)) a dose." }
        return "The Mac can bolus."
    }
}

/// Pairing, step by step. Closing it before both sides have said yes keeps nothing.
struct MacPairingSheet: View {
    let mac: MacCentral
    @Environment(\.dismiss) private var dismiss
    /// The Mac paired when it opened: another one means this pairing is done.
    @State private var before: PairedPeer?

    var body: some View {
        NavigationStack {
            MacPairingSteps(
                progress: mac.pairing, problem: mac.bluetoothProblem, accept: mac.acceptCode, again: begin
            )
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear {
            before = mac.peer
            begin()
        }
        .onChange(of: mac.peer) { _, peer in if peer != nil, peer != before { dismiss() } }
        .onDisappear { mac.endPairing() }
    }

    private func begin() { mac.beginPairing(name: UIDevice.current.name) }
}

/// What the sheet shows at each step.
struct MacPairingSteps: View {
    let progress: PairingProgress?
    let problem: String?
    let accept: () -> Void
    let again: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            switch progress {
            case .looking, nil:
                ProgressView()
                Text("On your Mac, open faBolus and choose Pair an iPhone.")
            case .compare(let code, let name):
                Text("Does \(name) show this code?")
                digits(code)
                Button("Yes, they match") { accept() }.buttonStyle(.borderedProminent)
                Text("If the codes differ, tap Cancel. Someone else's device may be answering.")
                    .font(.footnote).foregroundStyle(.secondary)
            case .waitingForOther(let code):
                digits(code)
                ProgressView()
                Text("Now say yes on the Mac.")
            case .failed(let why):
                Label(why, systemImage: "xmark.octagon").foregroundStyle(.red)
                Button("Try again") { again() }.buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    /// Read out one digit at a time, as it's compared.
    private func digits(_ code: String) -> some View {
        Text(code.prefix(3) + " " + code.suffix(3))
            .font(.system(size: 44, weight: .semibold, design: .monospaced))
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }
}

/// The one switch that keeps every remote from changing anything, on each remote's page.
struct RemotesViewOnlySection: View {
    @Bindable var settings: AppSettings
    /// On the Pebble's page, where "the watch" alone would leave open which.
    var namesPebble = false

    var body: some View {
        Section {
            Toggle(
                namesPebble
                    ? "Pebble, Garmin, Mac and Live Activity view only" : "Watch, Mac and Live Activity view only",
                isOn: $settings.remotesReadOnly)
        } footer: {
            Text(
                "Stops \(namesPebble ? "both watches" : "the watch"), the Mac and the Live Activity from bolusing or changing the pump; cancelling a bolus and clearing alerts still work. The phone's own Read-only mode, under Safety & privacy, is a separate switch."
            )
        }
    }
}

extension EnvironmentValues {
    @Entry var macCentral: MacCentral?
}
