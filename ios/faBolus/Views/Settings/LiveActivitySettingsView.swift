import PhoneApp
import SwiftUI
import StatusContent
import faBolusCore

/// The Live Activity, on the Lock Screen and in the Dynamic Island.
struct LiveActivitySettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            if settings.liveActivityEnabled {
                Section {
                    LiveActivityPicture(settings: settings)
                } footer: {
                    Text("Example values. Tap a part to change it.").frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            Section {
                Toggle(isOn: $settings.liveActivityEnabled) {
                    Text("Live Activity")
                    Text("Lock Screen and Dynamic Island")
                }
            } footer: {
                Text(
                    "Starts now. iOS ends it after 8 hours, and opening faBolus starts it again. Shows stale if updates "
                        + "stop.")
            }
            if settings.liveActivityEnabled {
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
                            title: "Values below", allIDs: LiveActivityField.allCases.map(\.rawValue),
                            label: { LiveActivityField(rawValue: $0)?.label ?? $0 }, order: fields,
                            footer:
                                "The Dynamic Island shows the first ones that fit."
                        )
                    } label: {
                        LabeledContent("Values below", value: "\(settings.liveActivityLayout.fields.count) shown")
                    }
                } header: {
                    Text("Layout")
                }
                Section {
                    Picker("Chart hours", selection: layout(\.plotRangeHours)) {
                        ForEach(LiveActivityLayout.plotRangeOptions, id: \.self) { Text("\($0) h").tag($0) }
                    }
                    NavigationLink {
                        LiveActivityChartLinesView(settings: settings)
                    } label: {
                        LabeledContent(
                            "Chart lines", value: "\(LiveActivityChartLinesView.onCount(settings)) on")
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
                        "Also shows ⚠ while a pump alert is open, and a bolus from the Lock Screen while it runs."
                    )
                }
            }
        }
        .navigationTitle("Live Activity")
    }

    /// The compact view's choice, the trend arrow when none was made.
    private var compact: Binding<LiveActivityCompact> {
        Binding(
            get: { settings.liveActivityLayout.compact ?? .arrow }, set: { settings.liveActivityLayout.compact = $0 })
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
        .navigationTitle("Chart lines")
    }

    private func layout(_ key: WritableKeyPath<LiveActivityLayout, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings.liveActivityLayout[keyPath: key] }, set: { settings.liveActivityLayout[keyPath: key] = $0 })
    }
}

/// The card as the Lock Screen shows it, with example values, following each choice. A tap on its corner or its chart opens
/// that part's choices; the rows below hold the same ones, so VoiceOver has only those.
private struct LiveActivityPicture: View {
    @Bindable var settings: AppSettings

    private var card: LAView {
        let now = Date.now
        var snapshot = StatusSnapshot.placeholder(now: now)
        snapshot.unit = settings.glucoseUnit
        snapshot.plotStyle = settings.glucosePlotStyle
        return LAView(
            content: LiveActivityContent(snapshot: snapshot, layout: settings.liveActivityLayout), systemStale: false,
            now: now, ticking: false)
    }

    var body: some View {
        LockScreenView(view: card)
            .frame(maxWidth: .infinity).frame(height: settings.liveActivityLayout.style == .slim ? 90 : 160)
            .background(Color.black.opacity(0.88)).clipShape(RoundedRectangle(cornerRadius: 22))
            .environment(\.colorScheme, .dark).dynamicTypeSize(.large).allowsHitTesting(false)
            .overlay { parts }
            .accessibilityHidden(true)
    }

    @ViewBuilder private var parts: some View {
        if settings.liveActivityLayout.style == .fullBleed {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Color.clear.allowsHitTesting(false)
                    menu("Top right", $settings.liveActivityLayout.topRight, LiveActivityTopRight.allCases, \.label)
                }
                .frame(height: 60)
                hours
            }
        } else if settings.liveActivityLayout.style == .classic {
            hours
        }
    }

    private var hours: some View {
        menu(
            "Chart hours", $settings.liveActivityLayout.plotRangeHours, LiveActivityLayout.plotRangeOptions, \.hoursText
        )
    }

    private func menu<Value: Hashable>(
        _ title: String, _ value: Binding<Value>, _ options: [Value], _ label: KeyPath<Value, String>
    ) -> some View {
        Menu {
            Picker(title, selection: value) {
                ForEach(options, id: \.self) { Text($0[keyPath: label]).tag($0) }
            }
        } label: {
            Color.clear.contentShape(Rectangle())
        }
    }
}

extension Int {
    fileprivate var hoursText: String { "\(self) h" }
}
