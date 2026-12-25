import GlucoseSources
import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// Pump › CGM sensor: the pump's own Dexcom sensor, on a pump that is managed from the phone.
struct PumpCGMView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            PumpDexcomSection(model: model)
            PumpCGMToolsSection(model: model)
            PumpCGMSensorTypeSection(model: model)
            Section { PageRow("Backup CGM", .backupCGM, value: model.backupCGMName ?? "Off") }
        }
        .navigationTitle("CGM sensor")
    }
}

/// The backup CGM: which source, its status, its account or transmitter, and a test. One runs at a time, and it supplies
/// the glucose shown only while the pump's own is stale or missing. It works with no pump paired.
struct BackupCGMView: View {
    @Bindable var model: AppModel
    /// Times in the phone's time zone, or one set for the view (the snapshot tests').
    @Environment(\.timeZone) private var timeZone
    @State private var selection = ""
    @State private var username = ""
    @State private var password = ""
    @State private var region = ShareRegion.us
    @State private var transmitterID = ""
    @State private var saveMessage: String?
    @State private var test = CgmTestCoordinator()
    @State private var testState: CgmTestCoordinator.State?

    private var registry: GlucoseSourceRegistry { model.glucoseSources }

    var body: some View {
        Form {
            Section {
                Picker("Source", selection: $selection) {
                    Text("None").tag("")
                    ForEach(registry.descriptors) { source in
                        Label {
                            Text(source.name)
                        } icon: {
                            SensorFigure(backupSource: source.id).symbol
                        }
                        .tag(source.id)
                    }
                }
                .onChange(of: selection) { _, id in
                    Task { await model.backupSourcePicked(id.isEmpty ? nil : id) }
                }
                if let until = model.backupHeldOffUntil {
                    LabeledContent("Status") {
                        Text(
                            "Paused after repeated restarts, until \(until.formatted(.shortTime(in: timeZone)))"
                        )
                        .foregroundStyle(.orange).multilineTextAlignment(.trailing)
                    }
                } else if let status = model.backup?.status {
                    statusRow(status)
                } else if model.chosenBackupSourceID != nil {
                    LabeledContent("Status") { Text("Not running").foregroundStyle(.orange) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        "Shows glucose when the pump’s reading is stale or missing."
                    )
                    // A G7 has nothing to enter, so its one requirement sits here rather than in a section of its own.
                    if selection == GlucoseSourceRegistry.g7ID {
                        Text(
                            "Nothing to enter. Keep the Dexcom app paired and running."
                        )
                    }
                }
            }
            switch selection {
            case GlucoseSourceRegistry.shareID: shareSection
            case GlucoseSourceRegistry.g6ID: g6Section
            default: EmptyView()
            }
            if !selection.isEmpty { testSection }
        }
        .navigationTitle("Backup CGM")
        .onAppear {
            selection = model.chosenBackupSourceID ?? ""
            username = registry.account.username ?? ""
            region = registry.account.region
            transmitterID = registry.settings.g6TransmitterID ?? ""
            model.connect(test)
            test.onStateChanged = { testState = $0 }
            Task { await model.resumeBackupSourceAfterHold() }
        }
    }

    private func statusRow(_ status: GlucoseSourceStatus) -> some View {
        let (text, color): (String, Color) = {
            switch status {
            case .idle: return ("Not started", .secondary)
            case .needsSetup: return ("Needs setup", .orange)
            case .searching: return ("Connecting…", .secondary)
            case .connected: return ("Receiving readings", AppTheme.inRange)
            case .stale: return ("Connected, no recent reading", .orange)
            case .unavailable(let problem): return (problem.message, AppTheme.low)
            }
        }()
        return LabeledContent("Status") { Text(text).foregroundStyle(color).multilineTextAlignment(.trailing) }
    }

    private var shareSection: some View {
        Section {
            TextField("Username", text: $username).textContentType(.username).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(registry.account.hasPassword ? "Password (saved)" : "Password", text: $password)
                .textContentType(.password)
            Picker("Region", selection: $region) {
                Text("US").tag(ShareRegion.us)
                Text("Outside US").tag(ShareRegion.ous)
                Text("Asia-Pacific (Japan)").tag(ShareRegion.apac)
            }
            Button("Save and check") {
                Task {
                    do {
                        try await model.saveShareAccount(
                            username: username.trimmingCharacters(in: .whitespaces),
                            password: password.isEmpty ? nil : password, region: region)
                        password = ""
                        saveMessage = "Saved."
                    } catch {
                        saveMessage = "Not saved: \(error.localizedDescription)"
                    }
                }
            }
            .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty)
            if let saveMessage { Text(saveMessage).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Dexcom Share")
        } footer: {
            Text(
                "The account in the Dexcom app, with Share on."
            )
        }
    }

    private var g6Section: some View {
        Section {
            TextField("Transmitter ID (optional)", text: $transmitterID)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("Save transmitter ID") {
                Task {
                    do {
                        try await model.setG6TransmitterID(transmitterID)
                        saveMessage = transmitterID.isEmpty ? "Using the pump's transmitter ID." : "Saved."
                    } catch {
                        saveMessage = "That isn't a G6 transmitter ID (6 letters and numbers)."
                    }
                }
            }
            if let saveMessage { Text(saveMessage).font(.footnote).foregroundStyle(.secondary) }
            if let fromPump = model.pump.cgmHardwareInfo?.value, transmitterID.isEmpty {
                LabeledContent("From the pump", value: fromPump)
            }
        } header: {
            Text("Dexcom G6")
        } footer: {
            Text(
                "Keep the Dexcom app paired and running. Leave the ID blank to use the pump’s."
            )
        }
    }

    private var testSection: some View {
        Section {
            Button(testState?.inProgress == true ? "Testing…" : "Test") { Task { await test.start() } }
                .disabled(testState?.inProgress == true)
            if let testState, let outcome = testState.outcome {
                switch outcome {
                case .waiting:
                    Text("Waiting for a reading… \(testState.elapsedSeconds) s").font(.subheadline)
                case .success(let sample):
                    Label(
                        "Got \(model.settings.glucoseUnit.format(mgdl: sample.mgdl)) mg/dL, measured \(sample.date.formatted(.shortTime(in: timeZone)))",
                        systemImage: "checkmark.circle.fill"
                    )
                    .foregroundStyle(AppTheme.inRange)
                case .timeout(let detail):
                    Label(detail ?? "No reading yet.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(
                        .orange)
                }
            }
        } footer: {
            Text("Checks that the running source can get a reading.")
        }
    }
}

extension SensorFigure {
    /// The sensor a backup source reads; Dexcom Share can be either.
    init(backupSource id: String) {
        switch id {
        case GlucoseSourceRegistry.g6ID: self = .dexcomG6
        case GlucoseSourceRegistry.g7ID: self = .dexcomG7
        default: self = .generic
        }
    }
}
