import GlucoseSources
import PhoneApp
import PumpSession
import SwiftUI
import faBolusCore

/// Help, the diagnostics export, deleting data, and what this build is.
struct HelpDataView: View {
    @Bindable var model: AppModel
    /// The version and build shown; the snapshot test sets them, so its image doesn't change with each build.
    var version = AppModel.appVersion
    var build = AppRevision.commit
    @State private var export: DiagnosticsExport?
    @State private var reporting = false
    @State private var pumpLogRecords = 0
    @State private var pumpLogProblem: String?
    @State private var pumpLogReading = false
    @State private var pumpLogWaits = false
    @State private var pumpLogLacks = false
    @State private var pumpLogCounted = false
    @State private var pumpLogExporting = false
    @State private var settingsExporting = false
    @State private var settingsProblem: String?
    @State private var shared: SharedFile?
    @Environment(\.openURL) private var openURL

    /// The ways to reach faBolus, which say what to include.
    private static let feedbackPage = URL(string: "https://fabolus.org/feedback/")!

    private func exportDiagnostics() {
        Task { export = DiagnosticsExport(text: await model.diagnostics(), revision: AppRevision.commit) }
    }

    var body: some View {
        Form {
            Section {
                Link(destination: URL(string: "https://fabolus.org")!) {
                    Label("Help & documentation", systemImage: "questionmark.circle")
                }
                // A pump whose settings live only in the phone: its maker's own guide, linked and never copied.
                if let guide = model.pumpUserGuideURL {
                    Link(destination: guide) {
                        Label(PumpUserGuide.linkTitle, systemImage: "book")
                    }
                }
            }
            Section {
                LabeledContent("Version", value: version)
                LabeledContent("Build", value: build)
                NavigationLink {
                    SoftwareLicencesView()
                } label: {
                    Label(SoftwareLicences.title, systemImage: "doc.text")
                }
            } header: {
                Text("About")
            }
            Section {
                Button {
                    reporting = true
                } label: {
                    Label("Report a problem", systemImage: "exclamationmark.bubble")
                }
                Button {
                    exportDiagnostics()
                } label: {
                    Label("Export diagnostics", systemImage: "square.and.arrow.up")
                }
            } footer: {
                Text(
                    "The diagnostics file has your connection history, the pump’s identity, alerts and bolus outcomes, and how the connections did in earlier runs of the app. No pairing code, password or "
                        + "glucose readings. Share it only with people you trust.")
            }
            if let id = model.backupSourceID, [GlucoseSourceRegistry.g6ID, GlucoseSourceRegistry.g7ID].contains(id) {
                Section {
                    Button {
                        Task {
                            let text = await model.bluetoothCGMRecording() ?? ""
                            export = DiagnosticsExport(text: text, revision: AppRevision.commit, name: "dexcom-session")
                        }
                    } label: {
                        Label("Export Dexcom Bluetooth log", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text(
                        "What the transmitter sent since faBolus started, with glucose readings and its identity.")
                }
            }
            Section {
                PageRow(
                    "Backup & restore", .backup, value: model.automaticBackup.problem == nil ? nil : "Needs attention",
                    note: "faBolus’s settings and the pump’s, for a new iPhone or pump")
            }
            pumpSettingsSection
            pumpLogSection
            Section { PageRow("Set up faBolus", .setup, note: "Notifications, backup CGM, Live Activity, devices") }
            Section { PageRow("Delete data", .deleteData) }
            #if DEBUG
            Section {
                NavigationLink {
                    DebugMenuView(model: model)
                } label: {
                    Label("Debug", systemImage: "ladybug.fill")
                }
            }
            #endif
            Section {
            } footer: {
                Text(RegulatoryCopy.about)
            }
        }
        .navigationTitle("Help & data")
        .sheet(item: $export) { e in ShareSheet(items: [e.fileURL]) }
        .sheet(item: $shared) { file in ShareSheet(items: [file.url]) }
        .task(id: "\(model.settings.keepsPumpLog) \(model.lastHistorySyncedAt?.timeIntervalSince1970 ?? 0)") {
            pumpLogReading = await model.isReadingPumpLog()
            pumpLogWaits = await model.pumpLogWaitsForBattery()
            pumpLogLacks = await model.pumpLogLacksRecords()
            // Counting each once reads all of it, so not after every sync.
            let rough = await model.pumpLogRoughCount()
            if pumpLogReading || rough == 0 {
                pumpLogRecords = rough
                pumpLogCounted = false
            } else if !pumpLogCounted {
                pumpLogRecords = await model.pumpLogSummary().records
                pumpLogCounted = true
            }
        }
        .alert("Report a problem", isPresented: $reporting) {
            Button("Save diagnostics first") { exportDiagnostics() }
            Button("Open the feedback page") { openURL(Self.feedbackPage) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Say what you did, what happened and when. The diagnostics file helps: save it, then attach it from the "
                    + "feedback page. A report on GitHub is public.")
        }
    }
}

extension HelpDataView {
    /// The settings and profiles as a file to read, which the log doesn't have.
    private var pumpSettingsSection: some View {
        Section {
            Button {
                settingsExporting = true
                settingsProblem = nil
                Task {
                    switch await model.exportPumpSettings() {
                    case .file(let url): shared = SharedFile(url: url)
                    case .failed(let why): settingsProblem = why
                    }
                    settingsExporting = false
                }
            } label: {
                if settingsExporting {
                    HStack {
                        ProgressView()
                        Text("Reading the pump’s settings…")
                    }
                } else {
                    Label("Export settings and profiles", systemImage: "square.and.arrow.up")
                }
            }
            .disabled(settingsExporting)
            if let settingsProblem { Text(settingsProblem).foregroundStyle(.orange) }
        } footer: {
            Text("A text file of the pump’s profiles, limits, alerts, reminders and other settings.")
        }
    }

    /// The copy of the pump's whole log: the switch, how much there is, and the export.
    private var pumpLogSection: some View {
        Section {
            Toggle(
                "Keep the pump’s whole log",
                isOn: Binding(
                    get: { model.settings.keepsPumpLog },
                    set: { on in Task { pumpLogProblem = await model.setKeepsPumpLog(on) } }))
            if let pumpLogProblem { Text(pumpLogProblem).foregroundStyle(.orange) }
            if model.settings.pumpLogHasGap || pumpLogLacks {
                Text(
                    model.settings.pumpLogHasGap
                        ? "Some records couldn’t be saved." : "The pump didn’t send some of its records."
                ).foregroundStyle(.orange)
                Button("Read the pump’s log again") {
                    Task { pumpLogProblem = await model.readPumpLogAgain() }
                }
            }
            if pumpLogReading {
                Text(pumpLogWaits ? "Waiting for the pump’s battery to be charged" : "Reading older records…")
                    .foregroundStyle(.secondary)
            }
            if pumpLogRecords > 0 {
                LabeledContent("Records kept", value: pumpLogRecords.formatted())
                Button {
                    pumpLogExporting = true
                    pumpLogProblem = nil
                    Task {
                        switch await model.exportPumpLog() {
                        case .file(let url): shared = SharedFile(url: url)
                        case .failed(let why): pumpLogProblem = why
                        }
                        pumpLogExporting = false
                    }
                } label: {
                    if pumpLogExporting {
                        HStack {
                            ProgressView()
                            Text("Making the file…")
                        }
                    } else {
                        Label("Export the pump’s log", systemImage: "square.and.arrow.up")
                    }
                }
                .disabled(pumpLogExporting)
            }
        } footer: {
            Text(
                "Every record the pump wrote, kept on this iPhone until you delete the history. Turning it on reads the "
                    + "pump’s log from its oldest record. That can take hours and uses more of the pump’s battery, so "
                    + "charge the pump first. The exported file has your insulin, carbs, glucose, the pump’s serial "
                    + "number and your sensor’s codes, so share it only with people you trust.")
        }
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct DiagnosticsExport: Identifiable {
    let id = UUID()
    let fileURL: URL

    init(text: String, revision: String, name: String = "diagnostics") {
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("faBolus-\(name)-\(stamp).txt")
        // A comment line, so a Dexcom session export still parses as a `DexcomSessionLog`.
        try? ("# Build \(revision)\n" + text).write(to: fileURL, atomically: true, encoding: .utf8)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

#if DEBUG
/// Debug builds only: the practice pump instead of a real one, retesting a command the pump rejected, and the
/// developer tools for the pump (`DebugMenuSections`).
struct DebugMenuView: View {
    @Bindable var model: AppModel
    @AppStorage(DebugMock.key) private var mockPump = false
    @AppStorage(DebugMock.modelKey) private var mockModel = MockPump.PracticeModel.tslim.rawValue
    @State private var retestable: [PumpSession.RetestableCommand] = []

    var body: some View {
        Form {
            Section {
                Toggle("Use the practice pump", isOn: $mockPump)
                if mockPump {
                    Picker("Practice pump", selection: $mockModel) {
                        ForEach(MockPump.PracticeModel.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }
                }
            } footer: {
                Text("The real app with a scripted pump instead of Bluetooth. Close and reopen the app after a change.")
            }
            if model.isMock {
                Section("Make the practice pump") {
                    ForEach(MockPump.Scenario.allCases, id: \.self) { scenario in
                        Button(scenario.name) { DebugMock.pump.run(scenario) }
                    }
                }
            }
            Section("Now") {
                LabeledContent("Mock pump", value: model.isMock ? "on" : "off")
                LabeledContent("Logbook events", value: "\(model.logbook.count)")
            }
            Section {
                if retestable.isEmpty { Text("None") }
                ForEach(retestable) { command in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(command.name)
                            Text(Self.label(command.reason)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Retest") {
                            Task {
                                await model.retest(command)
                                retestable = await model.retestableCommands()
                            }
                        }
                    }
                }
            } header: {
                Text("Commands not sent to this pump")
            } footer: {
                Text(
                    "Retest forgets what this pump did with a command, so it's sent again. A command the pump doesn't have can make it drop the link once more."
                )
            }
            DebugPumpInfoSection(model: model)
            DebugLinkSection(model: model)
            PumpSoundTestSection(model: model)
            DebugLogsSection(model: model)
            DebugHistorySection(model: model)
            DebugOverridesSection(model: model)
            DebugPumpWritesSection(model: model)
        }
        .navigationTitle("Debug")
        .task { retestable = await model.retestableCommands() }
    }

    private static func label(_ reason: PumpSession.RetestableCommand.Reason) -> String {
        switch reason {
        case .unsupported: return "The pump doesn't answer it"
        case .suspected: return "The link dropped after it once"
        case .sittingOut: return "Errored on this connection"
        }
    }
}
#endif
