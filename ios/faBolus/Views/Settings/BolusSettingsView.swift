import MacCentral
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
                        + "and Live Activity don’t ask. A stale or flagged reading still adds no correction, and every "
                        + "other check stays.")
            }
            Section {
                Toggle(isOn: $settings.tiaMode) {
                    Text("Tia mode")
                    Text("Carbs in odd grams only")
                }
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
        var places: [String] = settings.mayBolus(from: .phone) ? ["iPhone"] : []
        if AppleWatchSetup.isInThisBuild, settings.mayBolus(from: .appleWatch) { places.append("Apple Watch") }
        if settings.mayBolus(from: .garmin) { places.append("Garmin") }
        if settings.macsMayBolus.contains(where: { settings.mayBolus(from: .mac($0)) }) { places.append("Mac") }
        if settings.liveActivityEnabled, settings.mayBolus(from: .liveActivity) { places.append("Live Activity") }
        return places.isEmpty ? "Nowhere" : places.joined(separator: ", ")
    }

    /// What one device may do, in a word or two, for its own page.
    func mayBolusText(_ place: BolusPlace) -> String {
        guard settings.mayBolus(from: place) else { return "View only" }
        return settings.remoteBolusLimitUnits.map { "Up to \(unitsText($0))" } ?? "Can bolus"
    }
}

/// Every place a bolus can start from, on one page, with one control each: view only until the user allows it, which asks
/// first, and one size limit for all but the phone. View only leaves cancelling a bolus and clearing alerts alone.
struct WhereToBolusView: View {
    @Bindable var model: AppModel
    @Environment(\.macCentral) private var macs
    @Environment(\.appleWatchSetup) private var appleWatch
    @State private var asking: Device?

    /// A place and what it is called.
    struct Device: Hashable {
        let place: BolusPlace
        let name: String
    }

    private var settings: AppSettings { model.settings }

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                control(Device(place: .phone, name: "This iPhone"))
            } footer: {
                Text("View only also stops changes to the pump from here.")
            }
            Section {
                control(
                    Device(place: .liveActivity, name: "Live Activity"),
                    note: settings.phoneReadOnly
                        ? "View only while this iPhone is"
                        : settings.liveActivityEnabled ? "Lock Screen and Dynamic Island" : "It’s off in Display"
                )
                .disabled(settings.phoneReadOnly)
                if appleWatch != nil { control(Device(place: .appleWatch, name: "Apple Watch")) }
                control(Device(place: .garmin, name: "Garmin"))
                ForEach(macs?.paired ?? [], id: \.slot) { mac in
                    control(Device(place: .mac(mac.slot), name: mac.peer?.peerName ?? "Mac"))
                }
                RemoteBolusLimitRows(settings: settings)
            } header: {
                Text("Other devices")
            } footer: {
                Text(
                    "Allowing one asks you first, and every bolus is confirmed where you start it. The largest bolus is for "
                        + "all of them; the pump’s own limits always apply.\n\nView only can still cancel a bolus and "
                        + "clear alerts.")
            }
        }
        .navigationTitle("Where you can bolus")
        .alert(
            asking.map { "Allow bolusing from \(Self.inQuestion($0))?" } ?? "",
            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking
        ) { device in
            Button("Allow bolusing") { settings.setMayBolus(true, from: device.place) }
            Button("Cancel", role: .cancel) {}
        } message: { device in
            Text(Self.warning(device))
        }
    }

    /// One place's one control. Allowing any but the phone asks first; view only takes effect at once.
    private func control(_ device: Device, note: String? = nil) -> some View {
        Picker(selection: allowed(device)) {
            Text("View only").tag(false)
            Text("Can bolus").tag(true)
        } label: {
            Text(device.name)
            if let note { Text(note) }
        }
    }

    private static func inQuestion(_ device: Device) -> String {
        switch device.place {
        case .phone: return "this iPhone"
        case .garmin: return "your Garmin"
        case .appleWatch: return "your Apple Watch"
        case .liveActivity: return "the Live Activity"
        case .mac: return device.name == "Mac" ? "this Mac" : device.name
        }
    }

    static func warning(_ device: Device) -> String {
        switch device.place {
        case .phone:
            return "This lets you deliver real insulin from this iPhone."
        case .garmin:
            return "This lets your Garmin deliver real insulin. It can’t tell whether it’s on your wrist, so take care "
                + "with accidental presses. You still confirm every bolus on the watch."
        case .appleWatch:
            return
                "This lets your Apple Watch deliver real insulin. Whoever has it unlocked could bolus. You still confirm every "
                + "bolus on the watch, and its page here can have it ask for the watch’s passcode too."
        case .liveActivity:
            return
                "This lets you deliver real insulin from the Live Activity on the Lock Screen, in the Dynamic Island and on a Mac that shows your iPhone's Live Activities. Every bolus needs 1 → 2 → 3 on the Live Activity, and iOS asks you to unlock before it goes."
        case .mac:
            return
                "This lets \(inQuestion(device)) deliver real insulin. Anyone at it while it’s unlocked and your iPhone is near could "
                + "bolus with one click, with no password or Touch ID. Lock it when you leave."
        }
    }

    private func allowed(_ device: Device) -> Binding<Bool> {
        Binding(
            get: { settings.mayBolus(from: device.place) },
            set: { on in
                if on, device.place != .phone {
                    asking = device
                } else {
                    settings.setMayBolus(on, from: device.place)
                }
            })
    }
}

/// The one size limit for every device's boluses but the phone's own.
struct RemoteBolusLimitRows: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Picker("Largest bolus from other devices", selection: $settings.remoteBolusLimitUnits) {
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
