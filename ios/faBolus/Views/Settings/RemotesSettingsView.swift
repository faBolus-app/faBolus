import PhoneApp
import SwiftUI
import faBolusCore

/// The Garmin watch: what it may do, its layout, and the watch link's state. Everything here reaches the
/// watch through the config message the next time it connects or at once if it's connected.
struct RemotesSettingsView: View {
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
                    "Off until you allow it, and every watch bolus needs the 1 → 2 → 3 confirm on the watch. The size limit applies to the Mac and the Live Activity too, and the pump's own limits always apply."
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
                Text("Watch bolus screen")
            } footer: {
                Text(afterSending + "The increments are the phone's, set under Settings › Bolus.")
            }
            Section {
                NavigationLink {
                    WatchLayoutSettingsView(settings: settings)
                } label: {
                    LabeledContent("Screens and chart", value: "\(settings.watchScreenOrder.count) screens")
                }
                NavigationLink {
                    WatchComplicationsSettingsView(settings: settings)
                } label: {
                    LabeledContent(
                        "Complications",
                        value: settings.complicationSlots.map(Self.complicationLabel).joined(separator: ", "))
                }
            } header: {
                Text("Watch layout")
            }
        }
        .navigationTitle("Watch")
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
        if settings.remotesReadOnly { return "The watch can view, not bolus." }
        if !settings.garminBolusEnabled { return "Bolusing from the watch is off." }
        if let limit = settings.remoteBolusLimitUnits {
            return "The watch can bolus, up to \(unitsText(limit)) a dose."
        }
        return "The watch can bolus."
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
                        label: RemotesSettingsView.complicationLabel,
                        order: complicationSlots, footer: "Up to three, besides glucose.")
                } label: {
                    LabeledContent(
                        "Complication slots",
                        value: settings.complicationSlots.map(RemotesSettingsView.complicationLabel)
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
