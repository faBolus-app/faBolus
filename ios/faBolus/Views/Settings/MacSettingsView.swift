import MacCentral
import PeerLink
import PhoneApp
import RemoteHost
import SwiftUI
import UIKit

/// The paired Macs, each with a page of its own, and pairing another.
struct MacSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.macCentral) private var macs
    @State private var pairing = false

    var body: some View {
        Form {
            Section {
                if let macs {
                    ForEach(macs.paired, id: \.slot) { mac in
                        NavigationLink {
                            MacPageView(model: model, macs: macs, mac: mac)
                        } label: {
                            LabeledContent(
                                mac.peer?.peerName ?? "", value: macs.bluetoothProblem ?? model.macLinkText(mac.slot))
                        }
                    }
                }
                Button(macs?.paired.isEmpty == false ? "Pair another Mac" : "Pair a Mac") { pairing = true }
                    .disabled(macs?.hasRoom != true)
            } header: {
                Text(macs.map { $0.paired.count > 1 } == true ? "Macs" : "Mac")
            } footer: {
                Text(
                    "The faBolus app in your Mac's menu bar shows what your iPhone knows. It talks to this iPhone over Bluetooth, encrypted, within about a room. It never talks to the pump. You can pair up to \(RemotePeer.macPlaces) Macs."
                )
            }
            if macs?.paired.isEmpty == false { RemotesViewOnlySection(settings: model.settings) }
        }
        .navigationTitle("Mac")
        .sheet(isPresented: $pairing) { if let macs { MacPairingSheet(macs: macs) } }
    }
}

/// One paired Mac: its link, what it may do, and letting go of it.
struct MacPageView: View {
    @Bindable var model: AppModel
    let macs: MacCentral
    let mac: MacLink
    @Environment(\.dismiss) private var dismiss
    @State private var confirmForget = false
    @State private var confirmBolus = false

    private var name: String { mac.peer?.peerName ?? "this Mac" }

    var body: some View {
        Form {
            Section {
                LabeledContent("Link", value: macs.bluetoothProblem ?? model.macLinkText(mac.slot))
                Button("Forget this Mac", role: .destructive) { confirmForget = true }
            }
            MacBolusSection(settings: model.settings, slot: mac.slot) { confirmBolus = true }
        }
        .navigationTitle(name)
        .confirmationDialog("Forget \(name)?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) {
                macs.forget(slot: mac.slot)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It stops getting anything from this iPhone until you pair it again.")
        }
        .confirmationDialog("Allow bolusing from \(name)?", isPresented: $confirmBolus, titleVisibility: .visible) {
            Button("Allow bolusing") { model.settings.macsMayBolus.insert(mac.slot) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This lets you deliver real insulin from \(name). Anyone at that Mac while it's unlocked and your iPhone is near could bolus: it asks to confirm with one click, not for a password or Touch ID. Lock the Mac when you leave it. You can turn this off any time."
            )
        }
    }
}

/// Whether one Mac may bolus: off until the user allows it, for that Mac alone.
struct MacBolusSection: View {
    @Bindable var settings: AppSettings
    let slot: Int
    /// Turning it on is asked about first.
    let ask: () -> Void

    private var isOn: Bool { settings.macsMayBolus.contains(slot) }

    var body: some View {
        Section {
            Text(summary).font(.subheadline).foregroundStyle(.secondary)
            Toggle(
                "Allow bolusing from this Mac",
                isOn: Binding(
                    get: { isOn }, set: { on in if on { ask() } else { settings.macsMayBolus.remove(slot) } }))
            if isOn { RemoteBolusLimitRows(settings: settings) }
        } header: {
            Text("Bolusing")
        } footer: {
            Text(
                "Off until you allow it, for this Mac alone, and every Mac bolus is confirmed on the Mac, with its dose shown. The size limit applies to your other Macs, the watch and the Live Activity too, and the pump's own limits always apply."
            )
        }
    }

    private var summary: String {
        if settings.remotesReadOnly { return "This Mac can view, not bolus." }
        if !isOn { return "Bolusing from this Mac is off." }
        if let limit = settings.remoteBolusLimitUnits { return "This Mac can bolus, up to \(unitsText(limit)) a dose." }
        return "This Mac can bolus."
    }
}

/// Pairing, step by step. Closing it before both sides have said yes keeps nothing.
struct MacPairingSheet: View {
    let macs: MacCentral
    @Environment(\.dismiss) private var dismiss
    /// The Macs paired when it opened: a new one means this pairing is done.
    @State private var before: [PairedPeer] = []

    var body: some View {
        NavigationStack {
            MacPairingSteps(
                progress: macs.pairing, problem: macs.bluetoothProblem, accept: macs.acceptCode, again: begin
            )
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear {
            before = peers
            begin()
        }
        .onChange(of: peers) { _, now in if now.contains(where: { !before.contains($0) }) { dismiss() } }
        .onDisappear { macs.endPairing() }
    }

    private var peers: [PairedPeer] { macs.paired.compactMap(\.peer) }
    private func begin() { macs.beginPairing(name: UIDevice.current.name) }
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

    var body: some View {
        Section {
            Toggle("Watches, Mac and Live Activity view only", isOn: $settings.remotesReadOnly)
        } footer: {
            Text(
                "Stops the watches, the Mac and the Live Activity from bolusing or changing the pump; cancelling a bolus and clearing alerts still work. The phone's own Read-only mode, under Safety & privacy, is a separate switch."
            )
        }
    }
}

extension EnvironmentValues {
    @Entry var macCentral: MacCentral?
}
