import MacCentral
import PebbleTransport
import PhoneApp
import SwiftUI
import faBolusCore

func unitsText(_ u: Double) -> String { u < 0.1 ? String(format: "%.2f U", u) : String(format: "%g U", u) }

/// How the bolus screens work, on the phone and every other device.
struct BolusSettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section { PageRow("Where you can bolus", .whereToBolus, value: model.whereToBolusSummary) }
            Section {
                Picker("Opens on", selection: $settings.defaultBolusMode) {
                    Text("Carbs").tag(BolusEntryMode.carbs)
                    Text("Units").tag(BolusEntryMode.units)
                }
                Picker("Unit step", selection: $settings.bolusIncrement) {
                    ForEach(AppSettings.bolusIncrements, id: \.self) { Text(unitsText($0)).tag($0) }
                }
                Picker("Carb step", selection: $settings.carbIncrement) {
                    ForEach(AppSettings.carbIncrements, id: \.self) { Text("\($0) g").tag($0) }
                }
            } footer: {
                Text("The steps are the same on the watch and Mac.")
            }
            Section { Toggle("Show the calculation", isOn: $settings.showBolusReasoning) }
            Section {
                Toggle("Choose the corrected dose for me", isOn: $settings.autoAcceptCorrection)
            } footer: {
                Text(
                    "Picks the added or reduced dose for you; on the phone, tap the other to change it. The watch, Mac "
                        + "and Lock Screen don’t ask. A stale or flagged reading still adds no correction, and every "
                        + "other check stays.")
            }
            Section {
                Toggle("Tia mode", isOn: $settings.tiaMode)
                if settings.tiaMode {
                    Picker("Even amounts", selection: $settings.tiaModeRounding) {
                        Text("Round down").tag(OddCarbs.Rounding.down)
                        Text("Round up").tag(OddCarbs.Rounding.up)
                    }
                }
            } footer: {
                Text(
                    "Odd grams only, everywhere but the pump. An even amount goes "
                        + (settings.tiaModeRounding == .down ? "down" : "up") + " a gram.")
            }
        }
        .navigationTitle("Bolus")
    }
}

extension AppModel {
    /// The devices that may bolus now, named.
    var whereToBolusSummary: String {
        var places: [String] = settings.phoneReadOnly ? [] : ["iPhone"]
        if !settings.remotesReadOnly {
            if settings.garminBolusEnabled, !settings.garminPaused { places.append("Garmin") }
            if settings.pebbleBolusEnabled, !settings.pebblePaused { places.append("Pebble") }
            if !settings.macsMayBolus.isEmpty { places.append("Mac") }
            if settings.liveActivityEnabled, settings.liveActivityBolusEnabled, !settings.phoneReadOnly {
                places.append("Lock Screen")
            }
        }
        return places.isEmpty ? "Nowhere" : places.joined(separator: ", ")
    }

    /// What one device may do, in a word or two, for its own page.
    func mayBolusText(_ allowed: Bool, paused: Bool = false) -> String {
        if paused { return "No" }
        if settings.remotesReadOnly { return "View only" }
        guard allowed else { return "No" }
        return settings.remoteBolusLimitUnits.map { "Up to \(unitsText($0))" } ?? "Yes"
    }
}

/// Every place a bolus can start from, on one page: each device is off until the user allows it, is asked about first,
/// and shares one size limit. View only stops boluses and pump changes and leaves cancelling and clearing alone.
struct WhereToBolusView: View {
    @Bindable var model: AppModel
    @Environment(\.macCentral) private var macs
    @Environment(\.pebbleRemote) private var pebble
    @State private var asking: Device?

    enum Device: Hashable {
        case garmin, pebble, liveActivity
        case mac(slot: Int, name: String)
    }

    private var settings: AppSettings { model.settings }
    /// The permission is for one pairing, so there's nothing to allow without it.
    private var hasPebble: Bool { pebble?.isPaired == true }

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                LabeledContent("This iPhone", value: settings.phoneReadOnly ? "View only" : "Yes")
                Toggle(isOn: allowed(.liveActivity)) {
                    Text("Lock Screen")
                    Text(settings.liveActivityEnabled ? "Live Activity" : "The Live Activity is off")
                }
                Toggle(isOn: allowed(.garmin)) {
                    Text("Garmin")
                    if settings.garminPaused { Text("Off in Connected devices") }
                }
                if hasPebble {
                    Toggle(isOn: allowed(.pebble)) {
                        Text("Pebble")
                        if settings.pebblePaused { Text("Off in Connected devices") }
                    }
                }
                ForEach(macs?.paired ?? [], id: \.slot) { mac in
                    Toggle(
                        mac.peer?.peerName ?? "Mac",
                        isOn: allowed(.mac(slot: mac.slot, name: mac.peer?.peerName ?? "this Mac")))
                }
            } footer: {
                Text("Turning one on asks you first, and every bolus is confirmed where you start it.")
            }
            Section {
                RemoteBolusLimitRows(settings: settings)
            } footer: {
                Text(
                    "For the Lock Screen, \(hasPebble ? "watches" : "Garmin") and Mac together. The pump’s own limits "
                        + "always apply.")
            }
            Section {
                Toggle("This iPhone", isOn: $settings.phoneReadOnly)
                Toggle(
                    "\(hasPebble ? "Watches" : "Garmin"), Mac and Lock Screen", isOn: $settings.remotesReadOnly)
            } header: {
                Text("View only")
            } footer: {
                Text("Stops boluses and pump changes. Cancelling a bolus and clearing alerts still work.")
            }
        }
        .navigationTitle("Where you can bolus")
        .alert(
            asking.map { "Allow bolusing from \(Self.name($0))?" } ?? "",
            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking
        ) { device in
            Button("Allow bolusing") { set(device, true) }
            Button("Cancel", role: .cancel) {}
        } message: { device in
            Text(Self.warning(device))
        }
    }

    private static func name(_ device: Device) -> String {
        switch device {
        case .garmin: return "your Garmin"
        case .pebble: return "your Pebble"
        case .liveActivity: return "the Lock Screen"
        case .mac(_, let name): return name
        }
    }

    static func warning(_ device: Device) -> String {
        switch device {
        case .garmin:
            return "This lets your Garmin deliver real insulin. It can’t tell whether it’s on your wrist, so take care "
                + "with accidental presses. You still confirm every bolus on the watch."
        case .pebble:
            return "This lets your Pebble deliver real insulin. It can’t tell whether it’s on your wrist, so anyone "
                + "holding it could bolus. You still confirm every bolus on the watch. Pairing it again turns this off."
        case .liveActivity:
            return
                "This lets you deliver real insulin from the Live Activity on the Lock Screen, in the Dynamic Island and on a Mac that shows your iPhone's Live Activities. Every bolus needs 1 → 2 → 3 on the Live Activity, and iOS asks you to unlock before it goes."
        case .mac(_, let name):
            return
                "This lets \(name) deliver real insulin. Anyone at it while it’s unlocked and your iPhone is near could "
                + "bolus with one click, with no password or Touch ID. Lock it when you leave."
        }
    }

    private func isAllowed(_ device: Device) -> Bool {
        switch device {
        case .garmin: return settings.garminBolusEnabled
        case .pebble: return settings.pebbleBolusEnabled
        case .liveActivity: return settings.liveActivityBolusEnabled
        case .mac(let slot, _): return settings.macsMayBolus.contains(slot)
        }
    }

    private func set(_ device: Device, _ on: Bool) {
        switch device {
        case .garmin: settings.garminBolusEnabled = on
        case .pebble: settings.pebbleBolusEnabled = on
        case .liveActivity: settings.liveActivityBolusEnabled = on
        case .mac(let slot, _):
            if on { settings.macsMayBolus.insert(slot) } else { settings.macsMayBolus.remove(slot) }
        }
    }

    private func allowed(_ device: Device) -> Binding<Bool> {
        Binding(get: { isAllowed(device) }, set: { on in if on { asking = device } else { set(device, false) } })
    }
}

/// The one size limit for every device's boluses but the phone's own.
struct RemoteBolusLimitRows: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Picker("Largest bolus from the others", selection: $settings.remoteBolusLimitUnits) {
            Text("No limit").tag(Double?.none)
            ForEach(options, id: \.self) { Text(unitsText($0)).tag(Double?.some($0)) }
        }
    }

    /// The choices, with a stored one that isn't among them, so it shows as it is.
    private var options: [Double] {
        let offered = AppSettings.remoteBolusLimitOptions
        guard let held = settings.remoteBolusLimitUnits, !offered.contains(held) else { return offered }
        return (offered + [held]).sorted()
    }
}
