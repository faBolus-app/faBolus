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
                        PageRow(
                            mac.peer?.peerName ?? "", .oneMac(mac.slot),
                            value: macs.bluetoothProblem ?? model.macLinkText(mac.slot))
                    }
                }
                Button(macs?.paired.isEmpty == false ? "Pair another Mac" : "Pair a Mac") { pairing = true }
                    .disabled(macs?.hasRoom != true)
            } footer: {
                Text(
                    "The faBolus app in your Mac’s menu bar works over Bluetooth, within about a room. Pair up to \(RemotePeer.macPlaces) Macs."
                )
            }
        }
        .navigationTitle("Mac")
        .sheet(isPresented: $pairing) { if let macs { MacPairingSheet(macs: macs) } }
    }
}

/// One paired Mac: its link, what it may do, and letting go of it.
struct MacPageView: View {
    @Bindable var model: AppModel
    let slot: Int
    @Environment(\.macCentral) private var macs
    @Environment(\.dismiss) private var dismiss
    @State private var confirmForget = false

    private var name: String { macs?.paired.first { $0.slot == slot }?.peer?.peerName ?? "this Mac" }

    var body: some View {
        Form {
            Section {
                LabeledContent("Link", value: macs?.bluetoothProblem ?? model.macLinkText(slot))
                PageRow(
                    "Can it bolus?", .whereToBolus,
                    value: model.mayBolusText(model.settings.macsMayBolus.contains(slot)))
            }
            Section { Button("Forget this Mac", role: .destructive) { confirmForget = true } }
        }
        .navigationTitle(name)
        .alert("Forget \(name)?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) {
                macs?.forget(slot: slot)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It stops getting anything from this iPhone until you pair it again.")
        }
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

extension EnvironmentValues {
    @Entry var macCentral: MacCentral?
}
