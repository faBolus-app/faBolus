import PhoneApp
import SwiftUI
import faBolusCore

/// Settings, grouped as Tandem's app groups them: the devices, then the app, then safety and help.
struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                if !RootView.showsLogbookTab(model) {
                    Section {
                        link("History", "clock.arrow.circlepath") {
                            LogbookContent(model: model).navigationTitle("History")
                        }
                    }
                }
                Section {
                    link("Pump", "cross.case.fill") { PumpSettingsView(model: model) }
                    link("CGM", "sensor.tag.radiowaves.forward.fill") { CgmSettingsView(model: model) }
                    link("Alerts & sounds", "bell.and.waves.left.and.right") {
                        AlertsSoundsSettingsView(model: model)
                    }
                    link("Bolus", "syringe.fill") { BolusSettingsView(settings: model.settings) }
                }
                Section {
                    link("Display", "chart.xyaxis.line") {
                        DisplaySettingsView(settings: model.settings, offersAlertLevels: model.offersChartAlertLevels)
                    }
                    link("Live Activity", "platter.filled.bottom.iphone") {
                        LiveActivitySettingsView(settings: model.settings)
                    }
                    link("Watch", "applewatch.radiowaves.left.and.right") { RemotesSettingsView(model: model) }
                    link("Mac", "menubar.dock.rectangle") { MacSettingsView(model: model) }
                    link("Pebble", "applewatch") { PebbleSettingsView(model: model) }
                    link("Hue lights", "lightbulb.led") { HueLightsSettingsView(hue: model.hueLights) }
                    if model.offersControlIQActivities {
                        link("Shortcuts & workouts", "figure.run") { ShortcutsGuideView() }
                    }
                }
                Section {
                    link("Safety & privacy", "lock.shield") { PrivacyDataView(model: model) }
                    link("About & help", "info.circle") { AboutSettingsView(model: model) }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func link<D: View>(_ title: String, _ icon: String, @ViewBuilder _ destination: () -> D) -> some View {
        NavigationLink(destination: destination()) { Label(title, systemImage: icon) }
    }
}

func unitsText(_ u: Double) -> String { u < 0.1 ? String(format: "%.2f U", u) : String(format: "%g U", u) }

/// Read-only mode on a screen of its own. The app opens it within Safety & privacy (`PrivacyDataView`).
struct SafetySettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form { ReadOnlyModeSection(settings: settings) }
            .navigationTitle("Read-only mode")
    }
}

struct ReadOnlyModeSection: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Section {
            Toggle("Read-only mode", isOn: $settings.phoneReadOnly)
        } footer: {
            Text(
                "This phone can't bolus, and the Bolus tab is hidden. Cancelling a bolus and clearing pump alerts "
                    + "still work. The watches and the Mac have their own switch, under Watch, Mac and Pebble.")
        }
    }
}

struct BolusSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Default mode", selection: $settings.defaultBolusMode) {
                    Text("Carbs").tag(BolusEntryMode.carbs)
                    Text("Units").tag(BolusEntryMode.units)
                }
                Picker("Unit increment", selection: $settings.bolusIncrement) {
                    ForEach(AppSettings.bolusIncrements, id: \.self) { Text(unitsText($0)).tag($0) }
                }
                Picker("Carb increment", selection: $settings.carbIncrement) {
                    ForEach(AppSettings.carbIncrements, id: \.self) { Text("\($0) g").tag($0) }
                }
            } header: {
                Text("Entry")
            } footer: {
                Text("The increments are the bolus screen's steps, on the phone, the watch and the Mac.")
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
                Text(tiaModeFooter)
            }
            Section {
                Toggle("Show the calculation", isOn: $settings.showBolusReasoning)
            } header: {
                Text("Calculator")
            } footer: {
                Text("Carbs, correction and active insulin, under the suggested dose.")
            }
            Section {
                Toggle("Auto-accept corrections", isOn: $settings.autoAcceptCorrection)
            } footer: {
                Text(
                    "Answers “Add a correction?” and “Reduce the bolus?” with yes: the phone picks the corrected dose "
                        + "(tap the other to change it), and the watch, the Mac and the Live Activity don't ask. A "
                        + "stale or flagged CGM reading still adds no correction, and every other check is still asked."
                )
            }
        }
        .navigationTitle("Bolus")
    }

    // Built apart from `body`: inline, the string sum with its two conditionals is too slow for Xcode 26's
    // type checker, which gives up on it.
    private var tiaModeFooter: String {
        let down = settings.tiaModeRounding == .down
        let direction = down ? "down" : "up"
        let example = down ? "5, 9, 15, 19 g" : "5, 11, 15, 21 g"
        return
            "Carbs are odd numbers of grams on the phone, the Live Activity, the watch and the Mac: an even amount goes "
            + "a gram \(direction) (with a 5 g step, \(example)). A dose with an even amount is refused. Carbs "
            + "entered on the pump aren't changed."
    }
}

/// The one set of freshness windows: the phone, the watch, the widgets and the Live Activity all use it. The app
/// shows it within Display.
struct FreshnessSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form { FreshnessSections(settings: settings) }
            .navigationTitle("Freshness")
    }
}

struct FreshnessSections: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Section {
            Picker("Mark stale after", selection: $settings.glucoseStaleMinutes) {
                ForEach(AppSettings.glucoseStaleOptions, id: \.self) { Text("\($0) min").tag($0) }
            }
            Picker("Then hide after", selection: $settings.glucoseHideDelayMinutes) {
                ForEach(AppSettings.glucoseHideDelayOptions, id: \.self) { Text(hideLabel($0)).tag($0) }
            }
        } header: {
            Text("Glucose freshness")
        } footer: {
            Text(
                "An older reading is shown greyed and never fills a correction, then as “—” after the hide delay. "
                    + "Age counts from when the reading was measured.")
        }
        Section {
            Picker("Mark stale after", selection: $settings.pumpStatusStaleMinutes) {
                ForEach(AppSettings.pumpStatusStaleOptions, id: \.self) { Text("\($0) min").tag($0) }
            }
        } header: {
            Text("Pump status freshness")
        } footer: {
            Text("Older reservoir, battery, basal and Control-IQ values show as “—”.")
        }
        Section {
            LabeledContent("Active insulin", value: "5 min")
            LabeledContent("Bolus calculator settings", value: "15 min")
        } header: {
            Text("Fixed freshness")
        } footer: {
            Text(
                "These guard doses and can't be changed. Every window here applies on the phone, the watch, the "
                    + "Mac, the widgets and the Live Activity alike.")
        }
    }

    private func hideLabel(_ minutes: Int?) -> String {
        switch minutes {
        case .none: return "Never"
        case .some(0): return "Right away"
        case .some(let m): return "\(m) min later"
        }
    }
}

/// The chart, the dashboard's cards and the freshness windows.
struct DisplaySettingsView: View {
    @Bindable var settings: AppSettings
    /// The paired pump's CGM alerts are set from the phone, so the chart can draw their levels.
    var offersAlertLevels = false

    var body: some View {
        Form {
            Section {
                Toggle("Show glucose", isOn: $settings.showGlucoseAxis)
                Toggle("Show insulin (IOB) line", isOn: $settings.showIOBAxis)
                Toggle("Show bolus bars", isOn: $settings.showBolusBars)
                Toggle("Show basal and suspensions", isOn: $settings.showBasal)
                Picker("Plot ceiling", selection: $settings.glucosePlotCeiling) {
                    ForEach(GlucosePlotScale.ceilingOptions, id: \.self) {
                        Text(GlucosePlotScale.boundLabel($0, unit: settings.glucoseUnit)).tag($0)
                    }
                }
                Picker("Plot floor", selection: $settings.glucosePlotFloor) {
                    ForEach(GlucosePlotScale.floorOptions, id: \.self) {
                        Text(GlucosePlotScale.boundLabel($0, unit: settings.glucoseUnit)).tag($0)
                    }
                }
                Picker("Plot style", selection: $settings.glucosePlotStyle) {
                    ForEach(GlucosePlotStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Show unit labels", isOn: $settings.showGlucoseUnitLabels)
                if offersAlertLevels {
                    Toggle("Show the pump's CGM alert levels", isOn: $settings.showPumpCGMAlertLimits)
                }
            } header: {
                Text("Chart")
            } footer: {
                Text(chartFooter)
            }
            Section {
                Toggle("Show statistics card", isOn: $settings.showStats)
                NavigationLink {
                    CustomizeListView(
                        title: "Details", allIDs: DetailsField.allIDs,
                        label: { DetailsField(rawValue: $0)?.label ?? $0 }, order: $settings.detailsOrder,
                        footer:
                            "Rows on the dashboard's Details card, below the chart. One your pump hasn't reported shows “—”.",
                        mayBeEmpty: true
                    )
                } label: {
                    LabeledContent("Details rows", value: "\(settings.detailsOrder.count) shown")
                }
                NavigationLink {
                    CustomizeListView(
                        title: "Pills", allIDs: StatusPill.allIDs, label: { StatusPill(rawValue: $0)?.label ?? $0 },
                        order: $settings.pillsOrder, footer: "Status pills on the dashboard.")
                } label: {
                    LabeledContent("Dashboard pills", value: "\(settings.pillsOrder.count) shown")
                }
            } header: {
                Text("Dashboard")
            } footer: {
                Text("The statistics card shows time in range, average, GMI and variability over the last day.")
            }
            FreshnessSections(settings: settings)
        }
        .navigationTitle("Display")
    }

    private var chartFooter: String {
        let style =
            "The plot style applies to every plot: this chart, the widgets, the Live Activity and the watch. A "
            + "reading past the plot's range is drawn at its edge as a hollow ring or a dotted line."
        guard offersAlertLevels else { return style }
        return style + " The pump's CGM alert levels are dashed lines, shown when those alerts are on."
    }
}

/// Reorder and hide a list of items; at least one stays.
struct CustomizeListView: View {
    let title: String
    let allIDs: [String]
    let label: (String) -> String
    @Binding var order: [String]
    let footer: String
    /// Every row can be hidden, for a list that needn't show anything.
    var mayBeEmpty = false

    /// A delete that would leave no item is refused, except where the list may be empty.
    static func canDelete(currentCount: Int, removingCount: Int) -> Bool { currentCount > removingCount }

    /// Each id once, in order: a list saved with a repeat shows and keeps it once.
    static func unique(_ ids: [String]) -> [String] {
        ids.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// `ids` with `id` shown last, once, however often it's added.
    static func adding(_ id: String, to ids: [String]) -> [String] { unique(ids + [id]) }

    /// A hidden row, kept apart from the shown row of the same id. With one identity for both, adding an
    /// item moved its button row into "Shown", where it had no controls and every tap added it again.
    private struct HiddenRow: Identifiable {
        let item: String
        var id: String { "hidden." + item }
    }

    var body: some View {
        let shown = Self.unique(order)
        List {
            Section {
                ForEach(shown, id: \.self) { Text(label($0)) }
                    .onMove { from, to in
                        var next = shown
                        next.move(fromOffsets: from, toOffset: to)
                        order = next
                    }
                    .onDelete { offsets in
                        guard mayBeEmpty || Self.canDelete(currentCount: shown.count, removingCount: offsets.count)
                        else { return }
                        var next = shown
                        next.remove(atOffsets: offsets)
                        order = next
                    }
            } header: {
                Text("Shown")
            } footer: {
                Text(footer + " Drag to reorder, swipe to hide.")
            }
            let hidden = allIDs.filter { !shown.contains($0) }.map(HiddenRow.init)
            if !hidden.isEmpty {
                Section("Hidden") {
                    ForEach(hidden) { row in
                        Button {
                            order = Self.adding(row.item, to: shown)
                        } label: {
                            Label(label(row.item), systemImage: "plus.circle.fill")
                        }
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(title)
    }
}
