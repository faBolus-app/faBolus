import PhoneApp
import SwiftUI
import StatusContent
import faBolusCore

/// The glucose Live Activity on the Lock Screen and in the Dynamic Island.
struct LiveActivitySettingsView: View {
    @Bindable var settings: AppSettings
    @State private var confirmBolus = false

    var body: some View {
        Form {
            Section {
                Toggle("Show Live Activity", isOn: $settings.liveActivityEnabled)
            } footer: {
                Text(
                    "Glucose on the Lock Screen, in the Dynamic Island, and on a Mac, in CarPlay or on an Apple Watch that mirrors your iPhone's Live Activities, while faBolus runs. It starts the next time you open the app and shows stale if updates stop."
                )
            }
            if settings.liveActivityEnabled {
                Section {
                    Toggle("Allow bolusing from the Live Activity", isOn: bolusBinding)
                } header: {
                    Text("Bolusing")
                } footer: {
                    Text(bolusFooter)
                }
                Section {
                    Picker("Style", selection: layout(\.style)) {
                        Text("Curve").tag(LiveActivityLayout.Style.fullBleed)
                        Text("Chips").tag(LiveActivityLayout.Style.classic)
                        Text("Slim").tag(LiveActivityLayout.Style.slim)
                    }
                    .pickerStyle(.segmented)
                    if settings.liveActivityLayout.style == .fullBleed {
                        Picker("Top right", selection: layout(\.topRight)) {
                            ForEach(LiveActivityTopRight.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                    NavigationLink {
                        CustomizeListView(
                            title: "Fields", allIDs: LiveActivityField.allCases.map(\.rawValue),
                            label: { LiveActivityField(rawValue: $0)?.label ?? $0 }, order: fields,
                            footer:
                                "What the Live Activity shows, in order. The Dynamic Island shows the first ones that fit."
                        )
                    } label: {
                        LabeledContent("Fields", value: "\(settings.liveActivityLayout.fields.count) shown")
                    }
                } header: {
                    Text("Layout")
                }
                Section {
                    Picker("Chart span", selection: layout(\.plotRangeHours)) {
                        ForEach(LiveActivityLayout.plotRangeOptions, id: \.self) { Text("\($0) h").tag($0) }
                    }
                    NavigationLink {
                        LiveActivityChartLinesView(settings: settings)
                    } label: {
                        LabeledContent(
                            "Axes and range lines", value: "\(LiveActivityChartLinesView.onCount(settings)) on")
                    }
                } header: {
                    Text("Chart")
                }
                Section {
                    Picker("Beside the glucose", selection: compact) {
                        ForEach(LiveActivityCompact.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } header: {
                    Text("Dynamic Island and Mac menu bar")
                } footer: {
                    Text(
                        "The small view shows the glucose, a ⚠ while a pump alert is open, and this. During a bolus from the Live Activity it shows the bolus instead."
                    )
                }
            }
        }
        .navigationTitle("Live Activity")
        .confirmationDialog(
            "Allow bolusing from the Live Activity?", isPresented: $confirmBolus, titleVisibility: .visible
        ) {
            Button("Allow bolusing") { settings.liveActivityBolusEnabled = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This lets you deliver real insulin from the Live Activity on the Lock Screen, in the Dynamic Island and on a Mac that shows your iPhone's Live Activities. Every bolus needs 1 → 2 → 3 on the Live Activity, and iOS asks you to unlock before it goes. You can turn this off any time."
            )
        }
    }

    /// The compact view's choice, the trend arrow when none was made.
    private var compact: Binding<LiveActivityCompact> {
        Binding(
            get: { settings.liveActivityLayout.compact ?? .arrow }, set: { settings.liveActivityLayout.compact = $0 })
    }

    private var bolusBinding: Binding<Bool> {
        Binding(
            get: { settings.liveActivityBolusEnabled },
            set: { on in if on { confirmBolus = true } else { settings.liveActivityBolusEnabled = false } })
    }

    private var bolusFooter: String {
        if settings.remotesReadOnly || settings.phoneReadOnly {
            return "Read-only is on, so the Live Activity can't bolus. Cancel and clearing alerts still work."
        }
        let limit =
            settings.remoteBolusLimitUnits.map { " The remote limit of \(formatUnits($0)) a dose applies." } ?? ""
        return
            "Off until you allow it. Every bolus needs 1 → 2 → 3 on the Live Activity, and cancel and pump alerts are always there.\(limit)"
    }

    private func layout<V>(_ key: WritableKeyPath<LiveActivityLayout, V>) -> Binding<V> {
        Binding(
            get: { settings.liveActivityLayout[keyPath: key] }, set: { settings.liveActivityLayout[keyPath: key] = $0 })
    }

    private var fields: Binding<[String]> {
        Binding(
            get: { settings.liveActivityLayout.fields.map(\.rawValue) },
            set: { settings.liveActivityLayout.fields = $0.compactMap(LiveActivityField.init(rawValue:)) })
    }
}

/// The Live Activity chart's axis lines, ticks and range lines: rarely changed, so kept off the main screen.
struct LiveActivityChartLinesView: View {
    @Bindable var settings: AppSettings

    static func onCount(_ settings: AppSettings) -> Int {
        let l = settings.liveActivityLayout
        return [l.showXAxisLine, l.showYAxisLine, l.showXAxisTicks, l.showYAxisTicks, l.showRangeLines]
            .filter { $0 }.count
    }

    var body: some View {
        Form {
            Section {
                Toggle("Time axis line", isOn: layout(\.showXAxisLine))
                Toggle("Glucose axis line", isOn: layout(\.showYAxisLine))
                Toggle("Time ticks", isOn: layout(\.showXAxisTicks))
                Toggle("Glucose ticks", isOn: layout(\.showYAxisTicks))
                Toggle("Range lines (70 and 180)", isOn: layout(\.showRangeLines))
            }
        }
        .navigationTitle("Axes and range lines")
    }

    private func layout(_ key: WritableKeyPath<LiveActivityLayout, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings.liveActivityLayout[keyPath: key] }, set: { settings.liveActivityLayout[keyPath: key] = $0 })
    }
}
