import MacCentral
import PebbleTransport
import PhoneApp
import PumpSession
import SwiftUI
import faBolusCore

/// What shows or repeats what this iPhone knows. Only a Pebble talks to the pump, and only while the user has given it one.
struct ConnectedDevicesView: View {
    @Bindable var model: AppModel
    @Environment(\.watchSetup) private var watch
    @Environment(\.pebbleRemote) private var pebble
    @Environment(\.macCentral) private var macs

    var body: some View {
        List {
            Section {
                row("Garmin", .garmin, garmin, "applewatch")
                row("Pebble", .pebble, pebbleText, "applewatch")
                row("Mac", .mac, mac, "menubar.dock.rectangle")
                row("Hue lights", .hue, onOff(model.hueLights.settings.enabled), "lightbulb.led")
            } footer: {
                Text(footer)
            }
        }
        .navigationTitle("Connected devices")
    }

    private var footer: String {
        switch model.pumpHolder {
        case .phone: return "They get everything from this iPhone, never from the pump."
        case .watch(.some): return "The Pebble has the pump. The others get everything from this iPhone."
        // Nobody has it, or both say so: the Pebble's page and Home say which.
        case .watch(nil), .both: return "The Garmin, the Mac and the lights get everything from this iPhone."
        }
    }

    private var garmin: String {
        guard let watch else { return "Not in this build" }
        guard watch.deviceName != nil else { return "Not set up" }
        // Read first: the name isn't observed, but choosing a watch changes the link, which redraws the page.
        let link = model.watch?.settingsText ?? "—"
        return model.settings.garminPaused ? "Off" : link
    }

    private var pebbleText: String {
        guard let pebble, pebble.watchName != nil else { return "Not paired" }
        if pebble.isPaired, model.settings.pebblePaused { return "Off" }
        return PebbleSettingsView.words(pebble.status)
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
