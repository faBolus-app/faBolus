import PebbleTransport
import PhoneApp
import SwiftUI
import faBolusCore

/// The watches: a page for each, and what they share. Everything here reaches them through the config message the
/// next time they connect, or at once if they're connected.
struct RemotesSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.watchSetup) private var garmin
    @Environment(\.pebbleRemote) private var pebble

    private var settings: AppSettings { model.settings }

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                NavigationLink {
                    GarminSettingsView(model: model)
                } label: {
                    LabeledContent("Garmin", value: garminText)
                }
                if garmin?.deviceName != nil { Toggle("Use the Garmin with faBolus", isOn: used(\.garminPaused)) }
                NavigationLink {
                    PebbleSettingsView(model: model)
                } label: {
                    LabeledContent("Pebble", value: pebbleText)
                }
                if pebble?.isPaired == true { Toggle("Use the Pebble with faBolus", isOn: used(\.pebblePaused)) }
            } footer: {
                Text(
                    "You can use one or both, at the same time. Turning one off here keeps it paired, but it gets no readings or alerts and can't bolus until you turn it on again. A cancel from it still works."
                )
            }
            RemotesViewOnlySection(settings: settings)
            Section {
                Picker("Default mode", selection: $settings.watchDefaultBolusMode) {
                    Text("Carbs").tag(BolusEntryMode.carbs)
                    Text("Units").tag(BolusEntryMode.units)
                }
                Picker("After sending, show", selection: $settings.watchClockAfterBolus) {
                    Text("Bolus screen").tag(false)
                    Text("Clock screen").tag(true)
                }
                if settings.watchClockAfterBolus {
                    if !settings.watchScreenOrder.contains(WatchScreen.clock.rawValue) {
                        Button("Show the clock screen on the watch") {
                            settings.watchScreenOrder.append(WatchScreen.clock.rawValue)
                        }
                    }
                    NavigationLink {
                        WatchClockSettingsView(settings: settings)
                    } label: {
                        LabeledContent("Bolus on the clock screen", value: settings.watchClock.bolusPlaceLabel)
                    }
                }
                LabeledContent(
                    "Increments", value: "\(unitsText(settings.bolusIncrement)), \(settings.carbIncrement) g")
            } header: {
                Text("Bolus screen")
            } footer: {
                Text(afterSending + "For both watches. The increments are the phone's, set under Settings › Bolus.")
            }
            Section {
                NavigationLink {
                    WatchLayoutSettingsView(settings: settings)
                } label: {
                    LabeledContent("Screens and chart", value: "\(settings.watchScreenOrder.count) screens")
                }
            } header: {
                Text("Layout")
            } footer: {
                Text("For both watches.")
            }
        }
        .navigationTitle("Watch")
    }

    /// What the clock screen after a bolus means for following it, or nothing while the bolus screen shows.
    private var afterSending: String {
        guard settings.watchClockAfterBolus else { return "" }
        if !settings.watchScreenOrder.contains(WatchScreen.clock.rawValue) {
            return "The watch doesn't show its clock screen now, so it goes to the bolus screen. "
        }
        if settings.watchClock.bolusPlaceLabel == "Nowhere" {
            return "Choose where the clock screen shows the bolus. Until then the watch goes to the bolus screen. "
        }
        return "The clock screen shows the bolus as a drop, and a tap on it opens the bolus screen, where Cancel is. "
    }

    /// On is the watch in use; the setting stores the pause.
    private func used(_ paused: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(get: { !settings[keyPath: paused] }, set: { settings[keyPath: paused] = !$0 })
    }

    private var garminText: String {
        guard let garmin else { return "Not in this build" }
        // Read first: the name isn't observed, but choosing a watch changes the link, which redraws the page.
        let link = model.watch?.settingsText ?? "—"
        if garmin.deviceName == nil { return "Not chosen" }
        return settings.garminPaused ? "Off" : link
    }

    private var pebbleText: String {
        guard let pebble, pebble.watchName != nil else { return "Not paired" }
        if pebble.isPaired, settings.pebblePaused { return "Off" }
        return PebbleSettingsView.words(pebble.status)
    }
}

/// The Garmin watch: choosing it, its link, what it may do, and its complications.
struct GarminSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.watchSetup) private var watch
    @State private var confirmBolus = false

    private var settings: AppSettings { model.settings }

    /// The docs site's page on getting the watch app onto a watch.
    static let watchAppGuide = URL(string: "https://fabolus.org/build/garmin-build/")!

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                if let watch {
                    LabeledContent("Watch", value: watch.deviceName ?? "Not chosen")
                    LabeledContent("Link", value: linkText)
                    Button("Choose watch in Garmin Connect") { watch.selectDevice() }
                    Link("How to install the watch app", destination: Self.watchAppGuide)
                    if watch.deviceName != nil { Button("Forget watch", role: .destructive) { watch.forgetDevice() } }
                } else {
                    Label("Garmin not included in this build", systemImage: "exclamationmark.triangle").foregroundStyle(
                        .secondary)
                }
            } header: {
                Text("Garmin watch")
            } footer: {
                if watch == nil {
                    Text(
                        "This build was compiled without Garmin's Connect IQ SDK. Add the SDK and rebuild to use a watch."
                    )
                }
            }
            Section {
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
                Toggle("Allow bolusing from the watch", isOn: bolusBinding)
                if settings.garminBolusEnabled {
                    RemoteBolusLimitRows(settings: settings)
                    Toggle("Say when the phone can't hear the watch", isOn: oneWayNotice)
                }
            } header: {
                Text("Bolusing")
            } footer: {
                Text(
                    "Off until you allow it, and every watch bolus needs the 1 → 2 → 3 confirm on the watch. The size limit applies to every remote, and the pump's own limits always apply."
                )
            }
            Section {
                NavigationLink {
                    WatchComplicationsSettingsView(settings: settings)
                } label: {
                    LabeledContent(
                        "Complications",
                        value: settings.complicationSlots.map(Self.complicationLabel).joined(separator: ", "))
                }
            } footer: {
                Text("What other watch faces can show.")
            }
        }
        .navigationTitle("Garmin")
        .confirmationDialog("Allow bolusing from the watch?", isPresented: $confirmBolus, titleVisibility: .visible) {
            Button("Allow bolusing") { settings.garminBolusEnabled = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This lets you deliver real insulin from your Garmin watch. A Garmin has no wrist detection, so take extra care that a bolus is never started by an accidental button press — it stays off until you allow it here, and every bolus still needs your confirmation on the watch. You can turn this off any time."
            )
        }
    }

    static func complicationLabel(_ id: String) -> String {
        switch id {
        case "iob": return "Active insulin"
        case "reservoir": return "Reservoir"
        case "battery": return "Pump battery"
        case "basal": return "Basal rate"
        default: return id
        }
    }

    private var summary: String {
        if settings.garminPaused { return "The watch is off in faBolus. Turn it on under Watch to use it." }
        if settings.remotesReadOnly { return "The watch can view, not bolus." }
        if !settings.garminBolusEnabled { return "Bolusing from the watch is off." }
        if let limit = settings.remoteBolusLimitUnits {
            return "The watch can bolus, up to \(unitsText(limit)) a dose."
        }
        return "The watch can bolus."
    }

    private var linkText: String { model.watch?.settingsText ?? "—" }

    private var bolusBinding: Binding<Bool> {
        Binding(
            get: { settings.garminBolusEnabled },
            set: { on in if on { confirmBolus = true } else { settings.garminBolusEnabled = false } })
    }

    /// On is the notice shown; the setting stores the mute.
    private var oneWayNotice: Binding<Bool> {
        Binding(get: { !settings.muteWatchOneWayNotice }, set: { settings.muteWatchOneWayNotice = !$0 })
    }
}

/// The one size limit for every remote's boluses, on the page of each that may bolus.
struct RemoteBolusLimitRows: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Toggle("Limit remote bolus size", isOn: limitOn)
        if let limit = settings.remoteBolusLimitUnits {
            Picker("Max per remote bolus", selection: limitValue(limit)) {
                ForEach(AppSettings.remoteBolusLimitOptions, id: \.self) { Text(unitsText($0)).tag($0) }
            }
        }
    }

    private var limitOn: Binding<Bool> {
        Binding(get: { settings.remoteBolusLimitUnits != nil }, set: { settings.remoteBolusLimitUnits = $0 ? 5 : nil })
    }

    private func limitValue(_ current: Double) -> Binding<Double> {
        Binding(get: { settings.remoteBolusLimitUnits ?? current }, set: { settings.remoteBolusLimitUnits = $0 })
    }
}

/// The watch app's screens, Details rows and chart: set once, so kept off the main Watch screen.
struct WatchLayoutSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    CustomizeListView(
                        title: "Watch screens", allIDs: WatchScreen.allIDs,
                        label: { WatchScreen(rawValue: $0)?.label ?? $0 },
                        order: $settings.watchScreenOrder, footer: "Screens of the watch app, in swipe order.")
                } label: {
                    LabeledContent("Screens", value: "\(settings.watchScreenOrder.count) shown")
                }
                Picker("Opens on", selection: $settings.watchDefaultScreen) {
                    ForEach(settings.watchScreenOrder, id: \.self) {
                        Text(WatchScreen(rawValue: $0)?.label ?? $0).tag($0)
                    }
                }
                NavigationLink {
                    CustomizeListView(
                        title: "Watch details", allIDs: DetailsField.watchIDs,
                        label: { DetailsField(rawValue: $0)?.label ?? $0 },
                        order: $settings.watchDetailsOrder, footer: "Rows of the watch's Details screen.",
                        mayBeEmpty: true)
                } label: {
                    LabeledContent("Details rows", value: "\(settings.watchDetailsOrder.count) shown")
                }
                NavigationLink {
                    WatchClockSettingsView(settings: settings)
                } label: {
                    LabeledContent("Clock screen", value: "\(settings.watchClock.shownCount) shown")
                }
            } header: {
                Text("Screens")
            }
            Section {
                NavigationLink {
                    WatchChartRangesView(settings: settings)
                } label: {
                    LabeledContent(
                        "Chart ranges", value: settings.watchChartRanges.map { "\($0)h" }.joined(separator: " "))
                }
                Toggle("Own chart bounds", isOn: ownBounds)
                if let floor = settings.watchPlotFloor, let ceiling = settings.watchPlotCeiling {
                    Picker("Plot ceiling", selection: bound(\.watchPlotCeiling, ceiling)) {
                        ForEach(GlucosePlotScale.ceilingOptions, id: \.self) {
                            Text(GlucosePlotScale.boundLabel($0, unit: settings.glucoseUnit)).tag($0)
                        }
                    }
                    Picker("Plot floor", selection: bound(\.watchPlotFloor, floor)) {
                        ForEach(GlucosePlotScale.floorOptions, id: \.self) {
                            Text(GlucosePlotScale.boundLabel($0, unit: settings.glucoseUnit)).tag($0)
                        }
                    }
                }
            } header: {
                Text("Chart")
            } footer: {
                Text("Without its own bounds, the watch's chart uses the phone's.")
            }
        }
        .navigationTitle("Screens and chart")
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

/// What the watch face complications show.
struct WatchComplicationsSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    CustomizeListView(
                        title: "Complications", allIDs: AppSettings.complicationFields,
                        label: GarminSettingsView.complicationLabel,
                        order: complicationSlots, footer: "Up to three, besides glucose.")
                } label: {
                    LabeledContent(
                        "Complication slots",
                        value: settings.complicationSlots.map(GarminSettingsView.complicationLabel)
                            .joined(separator: ", "))
                }
                Toggle("Show names (“IOB 1.25”)", isOn: $settings.complicationNames)
            } footer: {
                Text("Off, a slot shows its value alone. Each watch face decides what it draws.")
            }
        }
        .navigationTitle("Complications")
    }

    private var complicationSlots: Binding<[String]> {
        Binding(get: { settings.complicationSlots }, set: { settings.complicationSlots = Array($0.prefix(3)) })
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
                Text("The ranges a tap on the watch's chart steps through. At least one stays on.")
            }
        }
        .navigationTitle("Chart ranges")
    }
}

extension EnvironmentValues {
    @Entry var watchSetup: WatchSetup?
}
