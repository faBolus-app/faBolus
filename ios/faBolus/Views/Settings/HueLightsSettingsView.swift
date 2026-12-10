import HueLights
import PhoneApp
import SwiftUI
import faBolusDesign

/// Philips Hue: pairing with the bridge, which lights faBolus colors, and what they show by day and night.
/// Informational only: the lights never replace the app's or the pump's own alerts.
struct HueLightsSettingsView: View {
    @Bindable var hue: HueLightsModel
    @State private var manualHost = ""
    /// Times in the phone's time zone, or one set for the view (the snapshot tests').
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        Form {
            Section {
                Toggle("Hue lights", isOn: $hue.settings.enabled)
                statusRow
            } footer: {
                Text(
                    "Colors your Philips Hue lights from glucose and alerts. Informational only: it never replaces the app's or the pump's own alerts, and a light that can't be reached changes nothing else."
                )
            }
            bridgeSection
            if hue.bridge != nil {
                lightsSection
                daySection
                nightSection
                glucoseSection
                alertsSection
            }
        }
        .navigationTitle("Hue lights")
        .task { if hue.bridge != nil && hue.available.isEmpty { await hue.loadTargets() } }
    }

    // MARK: Status

    private var statusRow: some View {
        let (text, color): (String, Color) = {
            switch hue.status.link {
            case .notPaired: return ("Not paired", .secondary)
            case .idle: return ("Paired", .secondary)
            case .ok: return ("Working", AppTheme.inRange)
            case .failed(let failure, let since):
                return ("\(failure.message) (since \(since.formatted(.shortTime(in: timeZone))))", .orange)
            }
        }()
        return LabeledContent("Status") { Text(text).foregroundStyle(color).multilineTextAlignment(.trailing) }
    }

    // MARK: Bridge

    @ViewBuilder private var bridgeSection: some View {
        if let bridge = hue.bridge {
            Section {
                LabeledContent("Bridge", value: bridge.name ?? bridge.host)
                LabeledContent("Address", value: bridge.host)
                Button("Forget bridge", role: .destructive) { hue.forget() }
            } header: {
                Text("Bridge")
            } footer: {
                Text("Forgetting puts the lights back as they were first, when the bridge can be reached.")
            }
        } else {
            Section {
                pairingRow
                Button(hue.searching ? "Searching…" : "Find bridges") { Task { await hue.discover() } }
                    .disabled(hue.searching)
                ForEach(hue.discovered) { found in
                    Button {
                        hue.pair(host: found.host)
                    } label: {
                        LabeledContent(found.name, value: found.host)
                    }
                }
                HStack {
                    TextField("Bridge address", text: $manualHost)
                        .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Pair") { hue.pair(host: manualHost) }.disabled(manualHost.isEmpty)
                }
            } header: {
                Text("Pair a bridge")
            } footer: {
                Text(
                    "Press the round link button on the bridge, then tap a bridge or Pair within 30 seconds. faBolus asks for Local Network access the first time."
                )
            }
        }
    }

    @ViewBuilder private var pairingRow: some View {
        switch hue.pairing {
        case .idle:
            EmptyView()
        case .waitingForButton(let host, _):
            HStack {
                ProgressView()
                Text("Press the link button on the bridge at \(host)…")
                Spacer()
                Button("Cancel") { hue.cancelPairing() }
            }
        case .failed(let message):
            Text(message).foregroundStyle(.orange)
        }
    }

    // MARK: Lights

    private var lightsSection: some View {
        Section {
            if let error = hue.availableError { Text(error).foregroundStyle(.orange) }
            ForEach(hue.available) { target in
                Toggle(isOn: Binding(get: { hue.isChosen(target) }, set: { hue.setChosen(target, $0) })) {
                    Label(target.name, systemImage: icon(target.kind))
                }
            }
            Button("Reload") { Task { await hue.loadTargets() } }
        } header: {
            Text("Lights")
        } footer: {
            Text(
                "Rooms and zones are set in one command. Each light goes back to what it was when faBolus lets go of it. Switch one off while faBolus is lighting it and it stays off until something more urgent, or, for the glucose color, until you switch it on."
            )
        }
    }

    private func icon(_ kind: HueTarget.Kind) -> String {
        switch kind {
        case .room: "square.split.bottomrightquarter"
        case .zone: "square.dashed"
        case .light: "lightbulb"
        }
    }

    // MARK: Modes

    private var daySection: some View {
        Section {
            Picker("Day", selection: $hue.settings.dayMode) {
                ForEach(HueDayMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if hue.settings.dayMode != .off {
                LabeledContent("Brightness") {
                    Slider(value: $hue.settings.dayBrightness, in: HueSettings.brightnessRange, step: 1)
                    Text("\(Int(hue.settings.dayBrightness))%").monospacedDigit()
                }
            }
        } header: {
            Text("Day")
        } footer: {
            Text("Alerts only: the lights stay as you left them until an alert, show its color, then go back.")
        }
    }

    private var nightSection: some View {
        Section {
            Picker("Night", selection: $hue.settings.nightMode) {
                ForEach(HueNightMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            LabeledContent("Brightness") {
                Slider(value: $hue.settings.nightBrightness, in: HueSettings.nightBrightnessRange, step: 1)
                Text(
                    hue.settings.nightBrightness == HueLook.faintest
                        ? "Faintest" : "\(Int(hue.settings.nightBrightness))%"
                )
                .monospacedDigit()
            }
            Toggle("Night now", isOn: $hue.settings.nightByManualSwitch)
            Toggle("Night during a Focus", isOn: $hue.settings.nightFollowsFocus)
            if hue.settings.nightFollowsFocus {
                LabeledContent("Focus", value: hue.focusAsksForNight ? "Asking for night" : "Not asking")
            }
        } header: {
            Text("Night")
        } footer: {
            Text(
                "At night faBolus leaves lights that are on alone, and lights it lets go of go off. Faintest, the default, is the lowest brightness each bulb holds. For a Focus, add the faBolus filter to it in iOS Settings > Focus and turn on Hue night lights."
            )
        }
    }

    private var glucoseSection: some View {
        Section {
            Toggle("In range shows white", isOn: $hue.settings.inRangeWhite)
            Picker("No current reading", selection: $hue.settings.staleBehavior) {
                ForEach(HueStaleBehavior.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        } header: {
            Text("Glucose color")
        } footer: {
            Text(
                "Below 54 deep red, 54–69 red, 70–180 green, 181–250 yellow, above 250 orange. A stale reading never shows its color: staleness is from when it was measured."
            )
        }
    }

    private var alertsSection: some View {
        Section {
            ForEach(HueAlertGroup.allCases, id: \.self) { group in
                alertRow(group)
            }
        } header: {
            Text("Alert colors")
        } footer: {
            Text(
                "Highest first: when several are showing, the first one that's on colors the lights. These follow the pump and the app's own checks, not your notification settings: a notification turned off still lights its color here."
            )
        }
    }

    private func alertRow(_ group: HueAlertGroup) -> some View {
        let style = Binding(get: { hue.settings.style(for: group) }, set: { hue.settings.setStyle($0, for: group) })
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(group.label, isOn: style.enabled)
            if style.wrappedValue.enabled {
                Picker("Color", selection: style.color) {
                    ForEach(HueColor.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Text(group.detail).font(.footnote).foregroundStyle(.secondary)
        }
    }
}
