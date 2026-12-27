import MacCentral
import PhoneApp
import SwiftUI
import faBolusCore

/// What shows or repeats what this iPhone knows. None of them talks to the pump.
struct ConnectedDevicesView: View {
    @Bindable var model: AppModel
    @Environment(\.watchSetup) private var watch
    @Environment(\.macCentral) private var macs
    @Environment(\.appleWatchSetup) private var appleWatch

    var body: some View {
        List {
            Section {
                if let appleWatch { row("Apple Watch", .appleWatch, appleWatch.stageText, "applewatch") }
                row("Garmin", .garmin, garmin, "applewatch")
                row("Mac", .mac, mac, "menubar.dock.rectangle")
                row("Hue lights", .hue, onOff(model.hueLights.settings.enabled), "lightbulb.led")
                row("Nightscout", .nightscout, nightscout, "arrow.up.circle")
            } footer: {
                Text("They get everything from this iPhone, never from the pump.")
            }
            // The Pump tab has it too, where the pump's own sensor is; it changes only the app.
            Section {
                row("Backup CGM", .backupCGM, model.backupCGMName ?? "Not set up", "sensor.tag.radiowaves.forward")
            } footer: {
                Text("Shows glucose here while the pump has no reading.")
            }
        }
        .navigationTitle("Connected devices")
    }

    private var garmin: String {
        guard let watch else { return "Not in this build" }
        guard watch.deviceName != nil else { return "Not set up" }
        return model.watch?.settingsText ?? "—"
    }

    private var nightscout: String {
        guard model.nightscout.connection != nil else { return "Not connected" }
        if model.nightscout.problem != nil { return "Not sending" }
        return onOff(model.nightscout.isUploading)
    }

    private var mac: String {
        let names = (macs?.paired ?? []).compactMap(\.peer?.peerName)
        return names.isEmpty ? "Not paired" : names.joined(separator: ", ")
    }

    private func row(_ title: String, _ page: AppPage, _ value: String, _ symbol: String) -> some View {
        NavigationLink(value: page) {
            LabeledContent {
                Text(value)
            } label: {
                Label(title, systemImage: symbol)
            }
        }
    }
}
