import PhoneApp
import SwiftUI
import faBolusCore

/// What Home, the chart, the Lock Screen and the widgets show.
struct DisplaySettingsView: View {
    @Bindable var settings: AppSettings
    /// The paired pump's CGM alerts are set from the phone, so the chart can draw their levels.
    var offersAlertLevels = false

    var body: some View {
        Form {
            Section("Home") {
                NavigationLink {
                    CustomizeListView(
                        title: "Status tiles", allIDs: StatusPill.allIDs,
                        label: { StatusPill(rawValue: $0)?.label ?? $0 }, order: $settings.pillsOrder, footer: "")
                } label: {
                    LabeledContent("Status tiles", value: "\(settings.pillsOrder.count) shown")
                }
                NavigationLink {
                    CustomizeListView(
                        title: "Details rows", allIDs: DetailsField.allIDs,
                        label: { DetailsField(rawValue: $0)?.label ?? $0 }, order: $settings.detailsOrder, footer: "",
                        mayBeEmpty: true)
                } label: {
                    LabeledContent("Details rows", value: "\(settings.detailsOrder.count) shown")
                }
                Toggle(isOn: $settings.showStats) {
                    Text("Statistics")
                    Text("The last day: time in range, average, GMI")
                }
            }
            Section {
                Picker("Style", selection: $settings.glucosePlotStyle) {
                    ForEach(GlucosePlotStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                NavigationLink {
                    ChartRangeView(settings: settings)
                } label: {
                    LabeledContent(
                        "Range",
                        value: "\(label(settings.glucosePlotFloor))–\(label(settings.glucosePlotCeiling))")
                }
                NavigationLink {
                    ChartLinesView(settings: settings, offersAlertLevels: offersAlertLevels)
                } label: {
                    LabeledContent("Lines and labels", value: "\(linesOn) on")
                }
            } header: {
                Text("Chart")
            } footer: {
                Text(
                    "Style and range are for every chart. Readings outside the range sit at the edge, hollow or dotted."
                )
            }
            Section {
                PageRow(
                    "Lock Screen", .lockScreen, value: onOff(settings.liveActivityEnabled),
                    note: "Live Activity and Dynamic Island")
                PageRow("Widgets", .widgets)
                PageRow("Old readings", .oldReadings, value: "After \(settings.glucoseStaleMinutes) min")
            }
        }
        .navigationTitle("Display")
    }

    private func label(_ bound: Int) -> String { GlucosePlotScale.boundLabel(bound, unit: settings.glucoseUnit) }

    private var linesOn: Int {
        [
            settings.showGlucoseAxis, settings.showIOBAxis, settings.showBolusBars, settings.showBasal,
            settings.showGlucoseUnitLabels, offersAlertLevels && settings.showPumpCGMAlertLimits
        ]
        .filter { $0 }.count
    }
}

/// The lowest and highest glucose the charts draw.
struct ChartRangeView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Highest", selection: $settings.glucosePlotCeiling) {
                    ForEach(GlucosePlotScale.ceilingOptions, id: \.self) {
                        Text(GlucosePlotScale.boundLabel($0, unit: settings.glucoseUnit)).tag($0)
                    }
                }
                Picker("Lowest", selection: $settings.glucosePlotFloor) {
                    ForEach(GlucosePlotScale.floorOptions, id: \.self) {
                        Text(GlucosePlotScale.boundLabel($0, unit: settings.glucoseUnit)).tag($0)
                    }
                }
            } footer: {
                Text("The Garmin can have its own range.")
            }
        }
        .navigationTitle("Chart range")
    }
}

/// What Home's chart draws. The button beside the chart has the first four too.
struct ChartLinesView: View {
    @Bindable var settings: AppSettings
    var offersAlertLevels = false

    var body: some View {
        Form {
            Section {
                Toggle("Glucose", isOn: $settings.showGlucoseAxis)
                Toggle("Active insulin", isOn: $settings.showIOBAxis)
                Toggle("Boluses", isOn: $settings.showBolusBars)
                Toggle("Basal and stopped insulin", isOn: $settings.showBasal)
                Toggle("Unit labels", isOn: $settings.showGlucoseUnitLabels)
                if offersAlertLevels {
                    Toggle(isOn: $settings.showPumpCGMAlertLimits) {
                        Text("Pump’s glucose alert levels")
                        Text("Dashed, while those alerts are on")
                    }
                }
            }
        }
        .navigationTitle("Lines and labels")
    }
}

/// When a reading counts as old: the phone, the watch, the Mac, the widgets and the Live Activity all use it.
struct FreshnessSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form { FreshnessSections(settings: settings) }
            .navigationTitle("Old readings")
    }
}

struct FreshnessSections: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Section {
            Picker("Mark as old after", selection: $settings.glucoseStaleMinutes) {
                ForEach(AppSettings.glucoseStaleOptions, id: \.self) { Text("\($0) min").tag($0) }
            }
            Picker("Then hide after", selection: $settings.glucoseHideDelayMinutes) {
                ForEach(AppSettings.glucoseHideDelayOptions, id: \.self) { Text(hideLabel($0)).tag($0) }
            }
        } header: {
            Text("Glucose")
        } footer: {
            Text(
                "Counted from when it was measured. An old reading is greyed and never fills a correction"
                    + (settings.glucoseHideDelayMinutes == nil ? "." : ", then shows as “—”."))
        }
        Section {
            Picker("Mark as old after", selection: $settings.pumpStatusStaleMinutes) {
                ForEach(AppSettings.pumpStatusStaleOptions, id: \.self) { Text("\($0) min").tag($0) }
            }
        } header: {
            Text("Pump status")
        } footer: {
            Text(
                "Older reservoir, battery, basal and Control-IQ values show as “—”. Used on the phone, watch, Mac, "
                    + "widgets and Lock Screen alike. For a dose, active insulin is old after 5 min and the calculator’s "
                    + "settings after 15; those can’t be changed.")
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

/// How to add a widget, which only the user can do.
struct WidgetsHelpView: View {
    var body: some View {
        List {
            Section("On the Home Screen") {
                Label("Touch and hold an empty spot.", systemImage: "1.circle")
                Label("Tap Edit, then Add Widget.", systemImage: "2.circle")
                Label("Search for faBolus.", systemImage: "3.circle")
            }
            Section("On the Lock Screen") {
                Label("Touch and hold the Lock Screen.", systemImage: "1.circle")
                Label("Tap Customize, then the space under the time.", systemImage: "2.circle")
                Label("Choose faBolus.", systemImage: "3.circle")
            }
        }
        .navigationTitle("Widgets")
    }
}
