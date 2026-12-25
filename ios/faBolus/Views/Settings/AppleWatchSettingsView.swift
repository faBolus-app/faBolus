import PhoneApp
import SwiftUI
import faBolusCore

/// Everything for the Apple Watch: what it may do and how the faBolus app on it is laid out. A change reaches the watch at
/// once while its app is open, or when it is next opened.
struct AppleWatchSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.appleWatchSetup) private var watch

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                LabeledContent("faBolus on the watch", value: watch?.stageText ?? "Not in this build")
                PageRow(
                    "Can it bolus?", .whereToBolus, value: model.mayBolusText(.appleWatch))
            } footer: {
                if let help = watch?.help { Text(help) }
            }
            Section {
                Toggle("Ask for the passcode", isOn: $settings.appleWatchChecksWearer)
            } header: {
                Text("Before a bolus")
            } footer: {
                Text(
                    "Only when the watch has been off your wrist since you unlocked it. A watch with no passcode can’t "
                        + "bolus while this is on.")
            }
            Section("The faBolus app on your watch") {
                NavigationLink {
                    CustomizeListView(
                        title: "Watch screens", allIDs: AppleWatchLayout.screenIDs,
                        label: { WatchScreen(rawValue: $0)?.label ?? $0 }, order: layout.screens,
                        footer: "In swipe order.")
                } label: {
                    LabeledContent("Screens", value: "\(layout.wrappedValue.screens.count) shown")
                }
                Picker("Opens on", selection: layout.opensOn) {
                    ForEach(layout.wrappedValue.screens, id: \.self) {
                        Text(WatchScreen(rawValue: $0)?.label ?? $0).tag($0)
                    }
                }
                Picker("Bolus screen opens on", selection: layout.bolusMode) {
                    Text("Carbs").tag(BolusEntryMode.carbs)
                    Text("Units").tag(BolusEntryMode.units)
                }
                NavigationLink {
                    WatchChartView(
                        settings: model.settings, hours: layout.chartHours, floor: layout.plotFloor,
                        ceiling: layout.plotCeiling)
                } label: {
                    LabeledContent(
                        "Chart", value: layout.wrappedValue.plotFloor == nil ? "Same as iPhone" : "Its own range")
                }
                NavigationLink {
                    CustomizeListView(
                        title: "Details rows", allIDs: DetailsField.watchIDs,
                        label: { DetailsField(rawValue: $0)?.label ?? $0 }, order: layout.details, footer: "",
                        mayBeEmpty: true)
                } label: {
                    LabeledContent("Details rows", value: "\(layout.wrappedValue.details.count) shown")
                }
            }
            Section {
                Toggle(
                    isOn: Binding(
                        get: { model.settings.appleWatchDexcom.readsSensor },
                        set: { model.setAppleWatchReadsSensor($0) })
                ) {
                    Text("Read the Dexcom sensor")
                    Text("G7 and ONE+")
                }
                if model.canLendDexcomToWatch {
                    Toggle(
                        "Read Dexcom Share",
                        isOn: Binding(
                            get: { model.settings.appleWatchDexcom.isOn }, set: { model.setAppleWatchDexcom($0) }))
                } else {
                    PageRow("Add your Dexcom account", .backupCGM)
                }
            } header: {
                Text("Without the iPhone")
            } footer: {
                Text(
                    "Glucose for when the watch can’t reach this iPhone. It brings no alerts and allows no bolus.\n\nThe sensor "
                        + "needs Dexcom’s own app on the watch, with Direct to Apple Watch on. Dexcom Share needs Wi-Fi or "
                        + "cellular, and copies your Dexcom sign-in to the watch.")
            }
            Section("Your watch face") {
                Text(
                    "Touch and hold the watch face, tap Edit, and choose a faBolus complication. faBolus also has buttons "
                        + "for the watch’s Control Center."
                )
                .font(.callout).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Apple Watch")
    }

    /// Kept usable with every change: the screen it opens on is always one it shows.
    private var layout: Binding<AppleWatchLayout> {
        Binding(get: { model.settings.appleWatchLayout }, set: { model.settings.appleWatchLayout = $0.cleaned })
    }
}

extension AppleWatchSetup {
    /// Where the watch stands, in a word or two. Its app closed is how a watch is most of the day, so that is never said
    /// as a fault.
    var stageText: String {
        switch stage {
        case .noWatch: return "No Apple Watch paired"
        case .notInstalled: return "Not installed"
        case .installed(let open): return open ? "Open" : "Installed"
        }
    }

    var help: String? {
        guard stage == .notInstalled else { return nil }
        return "In the Watch app on this iPhone, find faBolus under Available Apps and tap Install."
    }
}

extension EnvironmentValues {
    @Entry var appleWatchSetup: AppleWatchSetup?
}
