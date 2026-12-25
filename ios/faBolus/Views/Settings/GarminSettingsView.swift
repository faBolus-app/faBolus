import PebbleTransport
import PhoneApp
import SwiftUI
import faBolusCore

/// Everything for the Garmin: what it may do, the faBolus app on it, and the values its own watch faces can show. It
/// reaches the watch at once if it's connected, or the next time it is.
struct GarminSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.watchSetup) private var watch
    @Environment(\.pebbleRemote) private var pebble

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                if let watch {
                    LabeledContent(watch.deviceName ?? "Watch", value: watch.deviceName == nil ? "Not chosen" : link)
                } else {
                    Label("Garmin not included in this build", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                PageRow(
                    "Can it bolus?", .whereToBolus,
                    value: model.mayBolusText(settings.garminBolusEnabled, paused: settings.garminPaused))
                if watch?.deviceName != nil {
                    Toggle("Use it with faBolus", isOn: settings.uses(\.garminPaused))
                }
            } footer: {
                if watch == nil {
                    Text("Add Garmin’s Connect IQ SDK and rebuild to use a watch.")
                } else if watch?.deviceName != nil {
                    Text(WatchAppSection.unused)
                }
            }
            WatchAppSection(settings: settings, shared: pebble?.isPaired == true ? "The Pebble uses these too." : nil)
            Section("Your watch’s own faces") {
                NavigationLink {
                    WatchFaceValuesView(settings: settings)
                } label: {
                    LabeledContent(
                        "Values for other watch faces",
                        value: "\(settings.complicationSlots.count) of \(WatchFaceValuesView.most)")
                }
            }
            if watch != nil {
                Section {
                    NavigationLink("Set up or change the watch") { WatchSetupView(model: model) }
                }
            }
        }
        .navigationTitle("Garmin")
    }

    private var link: String { model.watch?.settingsText ?? "—" }

    static func valueLabel(_ id: String) -> String {
        switch id {
        case "iob": return "Active insulin"
        case "reservoir": return "Reservoir"
        case "battery": return "Pump battery"
        case "basal": return "Basal rate"
        default: return id
        }
    }
}

/// What faBolus shows on a watch, the same on both kinds, so each one's page has it.
struct WatchAppSection: View {
    @Bindable var settings: AppSettings
    /// Says that the other watch uses these too, when there is one.
    var shared: String?

    /// What turning a watch off here means, on each one's page.
    static let unused =
        "Off, it stays paired but gets no readings or alerts and can’t bolus. A cancel from it still works."

    var body: some View {
        Section {
            NavigationLink {
                CustomizeListView(
                    title: "Watch screens", allIDs: WatchScreen.allIDs,
                    label: { WatchScreen(rawValue: $0)?.label ?? $0 }, order: $settings.watchScreenOrder,
                    footer: "In swipe order.")
            } label: {
                LabeledContent("Screens", value: "\(settings.watchScreenOrder.count) shown")
            }
            Picker("Opens on", selection: $settings.watchDefaultScreen) {
                ForEach(settings.watchScreenOrder, id: \.self) {
                    Text(WatchScreen(rawValue: $0)?.label ?? $0).tag($0)
                }
            }
            PageRow("faBolus clock", .watchClock, value: "\(settings.watchClock.shownCount) shown")
            Picker("Bolus screen opens on", selection: $settings.watchDefaultBolusMode) {
                Text("Carbs").tag(BolusEntryMode.carbs)
                Text("Units").tag(BolusEntryMode.units)
            }
            NavigationLink {
                WatchChartView(settings: settings)
            } label: {
                LabeledContent("Chart", value: settings.watchPlotFloor == nil ? "Same as iPhone" : "Its own range")
            }
            NavigationLink {
                CustomizeListView(
                    title: "Details rows", allIDs: DetailsField.watchIDs,
                    label: { DetailsField(rawValue: $0)?.label ?? $0 }, order: $settings.watchDetailsOrder,
                    footer: "", mayBeEmpty: true)
            } label: {
                LabeledContent("Details rows", value: "\(settings.watchDetailsOrder.count) shown")
            }
        } header: {
            Text("The faBolus app on your watch")
        } footer: {
            if let shared { Text(shared) }
        }
    }
}

extension AppSettings {
    /// On is the watch in use; the setting stores the pause.
    func uses(_ paused: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(get: { !self[keyPath: paused] }, set: { self[keyPath: paused] = !$0 })
    }
}

/// Choosing, installing and forgetting the watch.
struct WatchSetupView: View {
    @Bindable var model: AppModel
    @Environment(\.watchSetup) private var watch

    /// The docs site's page on getting the watch app onto a watch.
    static let watchAppGuide = URL(string: "https://fabolus.org/build/garmin-build/")!

    var body: some View {
        Form {
            Section {
                Button("Choose watch in Garmin Connect") { watch?.selectDevice() }
                Link("How to install the watch app", destination: Self.watchAppGuide)
            }
            Section {
                Toggle(isOn: oneWayNotice) {
                    Text("Say when the phone can’t hear the watch")
                    Text("The watch’s own alert")
                }
            }
            if watch?.deviceName != nil {
                Section { Button("Forget watch", role: .destructive) { watch?.forgetDevice() } }
            }
        }
        .navigationTitle("Set up the watch")
    }

    /// On is the notice shown; the setting stores the mute.
    private var oneWayNotice: Binding<Bool> {
        Binding(
            get: { !model.settings.muteWatchOneWayNotice }, set: { model.settings.muteWatchOneWayNotice = !$0 })
    }
}

/// The watch's chart: its ranges, and a scale of its own.
struct WatchChartView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    WatchChartRangesView(settings: settings)
                } label: {
                    LabeledContent(
                        "Hours shown", value: settings.watchChartRanges.map { "\($0)h" }.joined(separator: " "))
                }
            }
            Section {
                Toggle("Its own glucose range", isOn: ownBounds)
                if let floor = settings.watchPlotFloor, let ceiling = settings.watchPlotCeiling {
                    Picker("Highest", selection: bound(\.watchPlotCeiling, ceiling)) {
                        ForEach(GlucosePlotScale.ceilingOptions, id: \.self) {
                            Text(GlucosePlotScale.boundLabel($0, unit: settings.glucoseUnit)).tag($0)
                        }
                    }
                    Picker("Lowest", selection: bound(\.watchPlotFloor, floor)) {
                        ForEach(GlucosePlotScale.floorOptions, id: \.self) {
                            Text(GlucosePlotScale.boundLabel($0, unit: settings.glucoseUnit)).tag($0)
                        }
                    }
                }
            } footer: {
                Text("Off, it uses the iPhone’s.")
            }
        }
        .navigationTitle("Watch chart")
    }

    private var ownBounds: Binding<Bool> {
        Binding(
            get: { settings.watchPlotFloor != nil },
            set: { on in
                settings.watchPlotFloor = on ? settings.glucosePlotFloor : nil
                settings.watchPlotCeiling = on ? settings.glucosePlotCeiling : nil
            })
    }

    private func bound(_ key: ReferenceWritableKeyPath<AppSettings, Int?>, _ current: Int) -> Binding<Int> {
        Binding(get: { settings[keyPath: key] ?? current }, set: { settings[keyPath: key] = $0 })
    }
}

/// The values faBolus gives the watch faces that aren't its own, besides glucose.
struct WatchFaceValuesView: View {
    @Bindable var settings: AppSettings

    static let most = 3

    var body: some View {
        Form {
            Section {
                ForEach(0..<Self.most, id: \.self) { slot in
                    Picker("Value \(slot + 1)", selection: value(slot)) {
                        Text("Nothing").tag(String?.none)
                        ForEach(AppSettings.complicationFields, id: \.self) {
                            Text(GarminSettingsView.valueLabel($0)).tag(String?.some($0))
                        }
                    }
                }
            } footer: {
                Text("Three at most, besides glucose. Each watch face decides what it draws.")
            }
            Section {
                Toggle(isOn: $settings.complicationNames) {
                    Text("Show names")
                    Text("“IOB 1.25” instead of “1.25”")
                }
            }
        }
        .navigationTitle("Values for watch faces")
    }

    private func value(_ slot: Int) -> Binding<String?> {
        Binding(
            get: { settings.complicationSlots.indices.contains(slot) ? settings.complicationSlots[slot] : nil },
            set: { settings.complicationSlots = Self.choosing($0, for: slot, in: settings.complicationSlots) })
    }

    /// `slots` with `value` in `slot`. One already in another slot changes places with it, so none shows twice; the last
    /// one can't be removed.
    static func choosing(_ value: String?, for slot: Int, in slots: [String]) -> [String] {
        var next = (0..<most).map { slots.indices.contains($0) ? slots[$0] : nil }
        if let value, let other = next.firstIndex(of: value) { next[other] = next[slot] }
        next[slot] = value
        let kept = next.compactMap { $0 }
        return kept.isEmpty ? slots : kept
    }
}

struct WatchChartRangesView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                ForEach(AppSettings.watchChartRangeOptions, id: \.self) { hours in
                    Toggle(
                        "\(hours) hours",
                        isOn: Binding(
                            get: { settings.watchChartRanges.contains(hours) },
                            set: { on in
                                var ranges = Set(settings.watchChartRanges)
                                if on { ranges.insert(hours) } else if ranges.count > 1 { ranges.remove(hours) }
                                settings.watchChartRanges = ranges.sorted()
                            }))
                }
            } footer: {
                Text("A tap on the watch’s chart steps through these. At least one stays on.")
            }
        }
        .navigationTitle("Chart ranges")
    }
}

extension EnvironmentValues {
    @Entry var watchSetup: WatchSetup?
}
