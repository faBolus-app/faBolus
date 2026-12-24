#if DEBUG
import PhoneApp
import PumpSession
import SwiftUI
import faBolusCore

/// The pump's identity, software and link. The stored and routine values show at once; the rest come from reads made
/// on demand.
struct DebugPumpInfoSection: View {
    @Bindable var model: AppModel
    @State private var info: DebugPumpInfo?
    @State private var link: DebugLinkInfo?
    @State private var reading = false

    var body: some View {
        Section {
            row("API version", model.pump.apiVersion.map { "\($0.value.major).\($0.value.minor)" })
            row("Serial number", info?.serialNumber.map { String($0) })
            row("Part number", info?.partNumber.map { String($0) })
            row("ARM software", info?.armSoftwareVersion.map { String($0) })
            row("MSP software", info?.mspSoftwareVersion.map { String($0) })
            ForEach(info?.software ?? [], id: \.mcuType) { software in
                row(
                    "MCU \(software.mcuType) software",
                    "\(software.appVersion) (part \(software.appPartNumber), rev \(software.appRevision))")
                row(
                    "MCU \(software.mcuType) bootloader",
                    "\(software.bootloaderVersion) (part \(software.bootloaderPartNumber), "
                        + "rev \(software.bootloaderRevision))")
            }
            row("SoftDevice", info?.softDevice)
            row("Connection", "\(model.pump.link.rawValue), link \(link?.phase ?? "—")")
            row("Pump clock", info?.pumpClock.map(Self.pumpTime))
            row("Connect attempts", link.map { "\($0.connectAttempts), \($0.failedConnects) failed" })
            row("Failures in a row", link.map { String($0.flaps) })
            row("Last reconnect took", link?.lastReconnect.map { String(format: "%.1f s", $0) })
            row("Ready for", link?.readyFor.map { String(format: "%.0f s", $0) })
            Button("Read the pump's info") {
                reading = true
                Task {
                    info = await model.readPumpInfo()
                    link = await model.debugLinkInfo()
                    reading = false
                }
            }
            .disabled(reading || model.pump.link != .connected)
        } header: {
            Text("Pump info")
        } footer: {
            Text("Each MCU's software and the SoftDevice are read from a Mobi only.")
        }
        .task { link = await model.debugLinkInfo() }
    }

    private func row(_ label: String, _ value: String?) -> some View {
        LabeledContent(label, value: value ?? "—")
    }

    /// The pump's own wall clock, which has no time zone.
    private static func pumpTime(_ seconds: UInt32) -> String {
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        return InsulinDeliveryProfile.pumpEpoch.addingTimeInterval(TimeInterval(seconds)).formatted(
            Date.FormatStyle(date: .abbreviated, time: .standard, timeZone: utc))
    }
}

/// A one-off alarm read with its bits, and dropping the link.
struct DebugLinkSection: View {
    @Bindable var model: AppModel
    @State private var alarms: DebugAlarmStatus?
    @State private var alarmsUnread = false
    @State private var working = false

    var body: some View {
        Section {
            Button("Read the alarms") {
                working = true
                Task {
                    alarms = await model.readAlarmStatus()
                    alarmsUnread = alarms == nil
                    working = false
                }
            }
            .disabled(working || model.pump.link != .connected)
            if let alarms {
                LabeledContent("Bitmap", value: String(format: "0x%016llX", alarms.bitmap))
                if alarms.alarms.isEmpty { Text("No alarm bit set") }
                ForEach(alarms.alarms, id: \.bit) { alarm in
                    LabeledContent("Bit \(alarm.bit)", value: alarm.name ?? "unnamed")
                }
            } else if alarmsUnread {
                Text("The pump didn't answer.").foregroundStyle(.secondary)
            }
            Button("Drop the link and reconnect", role: .destructive) {
                working = true
                Task {
                    await model.forceDisconnect()
                    working = false
                }
            }
            // Mid-bolus it would only turn an outcome faBolus is about to hear into an unknown one.
            .disabled(working || model.pairing == nil || model.bolusGoingForDebugMenu)
        } header: {
            Text("Pump link")
        } footer: {
            Text("Dropping the link sends the pump nothing: faBolus closes it and connects again. Not during a bolus.")
        }
    }
}

/// Sets one kind of the pump's sounds, or all, to a level, beeps the pump and puts its own sounds back.
struct PumpSoundTestSection: View {
    @Bindable var model: AppModel
    @State private var kind = PumpSoundTestKind.all
    @State private var chosen = PumpSoundTestKind.all.choices[0]
    @State private var message: String?

    var body: some View {
        Section {
            Picker("Kind", selection: $kind) {
                ForEach(PumpSoundTestKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Sound", selection: $chosen) {
                ForEach(kind.choices) { Text($0.title).tag($0) }
            }
            Button(PumpSoundTestCopy.button) {
                message = nil
                Task { message = await model.testPumpSound(chosen.ask) }
            }
            if let said = PumpSoundTestCopy.step(model.pumpSoundTestStep) ?? message {
                Text(said).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text(PumpSoundTestCopy.title)
        } footer: {
            Text(available ? PumpSoundTestCopy.footer : PumpSoundTestCopy.unavailable)
        }
        .disabled(!available || model.pumpSoundTestStep.isRunning)
        // The same sound for the next kind when it has it.
        .onChange(of: kind) { _, next in
            chosen = next.choices.first { $0.title == chosen.title } ?? next.choices[0]
        }
    }

    private var available: Bool { model.offersPumpSounds && model.pump.link == .connected }
}

/// The control messages sent, the diagnostics export and clearing the log.
struct DebugLogsSection: View {
    @Bindable var model: AppModel
    @State private var export: DiagnosticsExport?

    var body: some View {
        Section {
            NavigationLink("Control messages sent") { ControlMessageLogView(model: model) }
            Button {
                Task { export = DiagnosticsExport(text: await model.diagnostics(), revision: AppRevision.commit) }
            } label: {
                Label("Export diagnostics", systemImage: "square.and.arrow.up")
            }
            Button("Clear the control message log", role: .destructive) {
                Task { await model.clearControlMessageLog() }
            }
        } header: {
            Text("Logs")
        }
        .sheet(item: $export) { e in ShareSheet(items: [e.fileURL]) }
    }
}

/// Every control message the session sent since launch, newest first, with how each ended.
struct ControlMessageLogView: View {
    @Bindable var model: AppModel
    @State private var entries: [ControlMessageLogEntry] = []

    var body: some View {
        List {
            if entries.isEmpty { Text("None sent") }
            ForEach(entries.reversed()) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(entry.request).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(entry.at, style: .time).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(entry.result).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Control messages")
        .refreshable { entries = await model.controlMessageLog() }
        .task { entries = await model.controlMessageLog() }
    }
}

/// The history sync's state, what the phone holds and the pump's log bounds.
struct DebugHistorySection: View {
    @Bindable var model: AppModel
    @State private var info: DebugHistoryInfo?

    var body: some View {
        Section {
            LabeledContent("Sync", value: String(describing: model.historySync))
            LabeledContent(
                "Last synced", value: info?.lastSynced?.formatted(date: .abbreviated, time: .standard) ?? "—")
            LabeledContent("Synced every", value: info.map { "\(Int($0.syncInterval)) s" } ?? "—")
            LabeledContent("Held", value: held)
            LabeledContent("Pump's records", value: info?.pumpEntries.map { String($0) } ?? "—")
            LabeledContent("Pump's first", value: info?.pumpFirst.map { String($0) } ?? "—")
            LabeledContent("Pump's last", value: info?.pumpLast.map { String($0) } ?? "—")
            Button("Read again") { Task { info = await model.historyLogInfo() } }
            Button("Sync history now") {
                Task {
                    await model.syncHistory()
                    info = await model.historyLogInfo()
                }
            }
            .disabled(model.pump.link != .connected)
        } header: {
            Text("History log")
        }
        .task { info = await model.historyLogInfo() }
    }

    private var held: String {
        guard let info else { return "—" }
        if info.held.isEmpty { return "None" }
        return info.held.map { "\($0.lowerBound)–\($0.upperBound)" }.joined(separator: ", ")
    }
}

/// The developer overrides: a delay on one request, fake answers from the scripted pump, the Mobi API window, and the
/// developer writes. All off by default.
struct DebugOverridesSection: View {
    @Bindable var model: AppModel
    @State private var overrides: DebugOverrides

    init(model: AppModel) {
        _model = Bindable(wrappedValue: model)
        _overrides = State(initialValue: model.debugOverrides)
    }

    /// The delays offered, seconds: faBolus's own list. nil is the request's own deadline and a second more, so the
    /// request always times out.
    private static let delays: [Double?] = [2, 5, 10, 30, 60, nil]
    /// The delay a newly chosen request starts with: one that doesn't time out, so a first pick doesn't time out
    /// every request of that kind by accident. The sure time-out is one choice away.
    private static let firstDelay: Double? = 5

    var body: some View {
        Section {
            Picker("Delay request", selection: delayedRequest) {
                Text("None").tag("")
                ForEach(PumpSession.delayableRequests, id: \.self) { Text($0).tag($0) }
            }
            Picker("By", selection: delaySeconds) {
                ForEach(Self.delays, id: \.self) { seconds in
                    Text(seconds.map { "\(Int($0)) s" } ?? "Its deadline + 1 s").tag(seconds)
                }
            }
            .disabled(overrides.requestDelay == nil)
        } header: {
            Text("Request delay")
        } footer: {
            Text(
                "Holds the chosen request back before it goes, and everything queued behind it. The hold counts "
                    + "against the request's own deadline, so one as long as the deadline makes it time out unsent. "
                    + "Applies at once.")
        }
        Section {
            Picker("Sensor type reply", selection: $overrides.fakeSensorTypeAcknowledgement) {
                Text("The pump's own").tag(Int?.none)
                ForEach(DebugOverrides.sensorTypeAcknowledgements) { choice in
                    Text("\(choice.label) (\(choice.code))").tag(Int?.some(choice.code))
                }
            }
            Toggle("G7 join never answered", isOn: $overrides.fakeG7JoinTimeout)
        } header: {
            Text("Fake replies")
        } footer: {
            Text("From the scripted pump only. Applies at once.")
        }
        Section {
            Toggle(DeveloperMenuCopy.apiUnrestricted, isOn: $overrides.mobiAPIWindow.unrestricted)
            versionPicker(DeveloperMenuCopy.apiMinimum, $overrides.mobiAPIWindow.minimum)
            versionPicker(DeveloperMenuCopy.apiMaximum, $overrides.mobiAPIWindow.maximum)
        } header: {
            Text(DeveloperMenuCopy.apiWindow)
        } footer: {
            Text(DeveloperMenuCopy.apiWindowFooter)
        }
        Section {
            Toggle(DeveloperMenuCopy.writesSwitch, isOn: $overrides.developerWrites)
        } footer: {
            Text(DeveloperMenuCopy.writesFooter)
        }
        .onChange(of: overrides) { _, changed in
            model.debugOverrides = changed
            if model.isMock { DebugMock.pump.applyFakeAnswers(changed) }
        }
    }

    private func versionPicker(_ label: String, _ selection: Binding<PumpAPIVersion?>) -> some View {
        Picker(label, selection: selection) {
            Text(DeveloperMenuCopy.usualWindow).tag(PumpAPIVersion?.none)
            ForEach(MobiAPIWindowOverride.versions, id: \.self) { version in
                Text("\(version.major).\(version.minor)").tag(PumpAPIVersion?.some(version))
            }
        }
        .disabled(overrides.mobiAPIWindow.unrestricted)
    }

    private var delayedRequest: Binding<String> {
        Binding(
            get: { overrides.requestDelay?.request ?? "" },
            set: { name in
                let seconds = overrides.requestDelay.map(\.seconds) ?? Self.firstDelay
                overrides.requestDelay = name.isEmpty ? nil : RequestDelay(request: name, seconds: seconds)
            })
    }

    private var delaySeconds: Binding<Double?> {
        Binding(
            get: { overrides.requestDelay.map(\.seconds) ?? Self.firstDelay },
            set: { seconds in overrides.requestDelay?.seconds = seconds })
    }
}

/// The developer writes: a factory reset, shelf mode and the test-firmware requests, each disabled with its reason
/// unless a Mobi is connected with them turned on. Filling the history log is shown, never sent.
struct DebugPumpWritesSection: View {
    @Bindable var model: AppModel
    @State private var askingReset = false
    @State private var typedSerial = ""
    @State private var askingShelf = false
    @State private var batteryPercent = 50
    @State private var delaySeconds = 0
    @State private var parameters = Array(repeating: "0", count: 6)
    @State private var working = false
    @State private var message: String?

    var body: some View {
        Section {
            Button(DeveloperMenuCopy.factoryReset, role: .destructive) {
                typedSerial = ""
                askingReset = true
            }
            .disabled(blocked)
            Button(DeveloperMenuCopy.shelfMode, role: .destructive) { askingShelf = true }.disabled(blocked)
        } header: {
            Text("Pump writes")
        } footer: {
            if let reason = model.developerWritesUnavailableReason { Text(reason) }
        }
        .alert(DeveloperMenuCopy.factoryResetQuestion, isPresented: $askingReset) {
            TextField(DeveloperMenuCopy.factoryResetSerialPrompt, text: $typedSerial).keyboardType(.numberPad)
            Button(DeveloperMenuCopy.factoryResetConfirm, role: .destructive) { reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            // A reset ends with faBolus forgetting the pump, so the charging-pad warning shows here too.
            Text([DeveloperMenuCopy.factoryResetDetail, model.unpairWarning].compactMap { $0 }.joined(separator: " "))
        }
        .confirmationDialog(DeveloperMenuCopy.shelfModeQuestion, isPresented: $askingShelf, titleVisibility: .visible) {
            Button(DeveloperMenuCopy.shelfModeConfirm, role: .destructive) { shelf() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(DeveloperMenuCopy.shelfModeDetail)
        }
        Section {
            Stepper(
                "\(DeveloperMenuCopy.batteryPercent) \(batteryPercent)%", value: $batteryPercent,
                in: DeveloperTestRequest.batteryPercentRange)
            Stepper(
                "\(DeveloperMenuCopy.delay) \(delaySeconds) s", value: $delaySeconds,
                in: DeveloperTestRequest.delaySecondsRange, step: 5)
            Button("\(DeveloperMenuCopy.send): \(DeveloperMenuCopy.batteryOverride)") {
                send(DeveloperTestRequest.batteryOverride(percent: batteryPercent, delaySeconds: delaySeconds))
            }
            .disabled(blocked)
            ForEach(0..<6, id: \.self) { index in
                TextField("Parameter \(index + 1)", text: $parameters[index]).keyboardType(.numberPad)
            }
            Button("\(DeveloperMenuCopy.send): \(DeveloperMenuCopy.genericTest)") { send(typedTest) }
                .disabled(blocked || typedTest == nil)
            if typedTest == nil {
                Text(DeveloperMenuCopy.genericTestForm).font(.footnote).foregroundStyle(.secondary)
            }
            LabeledContent(DeveloperMenuCopy.fillHistoryLogs, value: "Not offered")
            Text(DeveloperMenuCopy.fillHistoryLogsUnavailable).font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text(DeveloperMenuCopy.testRequests)
        } footer: {
            Text(DeveloperMenuCopy.testRequestsFooter)
        }
        if let message {
            Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var blocked: Bool { working || model.developerWritesUnavailableReason != nil }

    /// The six parameters typed, when each is a number and together they make a test faBolus sends.
    private var typedTest: DeveloperTestRequest? {
        let numbers = parameters.compactMap { UInt32($0) }
        return numbers.count == parameters.count ? DeveloperTestRequest(parameters: numbers) : nil
    }

    private func reset() {
        let serial = typedSerial
        run { await model.factoryReset(typedSerial: serial, chargingPadWarned: true) }
    }

    private func shelf() { run { await model.activateShelfMode() } }

    private func send(_ test: DeveloperTestRequest?) {
        guard let test else { return }
        run { await model.sendTestRequest(test) }
    }

    private func run(_ write: @escaping @MainActor () async -> DeveloperWriteResult) {
        working = true
        message = nil
        Task {
            message = await write().message
            working = false
        }
    }
}
#endif
