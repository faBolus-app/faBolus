import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The Pump tab: everything that changes the pump, and nothing that changes only the app. A pump with no screen of its own
/// is managed here; a t:slim's settings show as it reports them, since they change on its own screen.
struct PumpTabView: View {
    @Bindable var model: AppModel
    @Bindable var navigation: AppNavigation
    @State private var showPairing = false
    @State private var lastPress: ControlIQActivityPress?
    @State private var switching = false

    private var connected: Bool { model.pump.link == .connected }

    var body: some View {
        NavigationStack(path: $navigation.pump) {
            // Redrawn as time passes, not only when a reading changes: a temp rate read too long ago (during a link
            // loss, say) is shown marked as old, never as current.
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                Form {
                    if !model.launched, model.pairing == nil {
                        // The saved pairing is still being read.
                        EmptyView()
                    } else if model.pairing == nil {
                        noPump
                    } else if model.awaitsPumpModel {
                        waiting
                    } else if model.showsPumpStateCard {
                        managed
                    } else {
                        reported
                    }
                }
                .navigationTitle("Pump")
            }
            .opensAppPages(model)
        }
        .sheet(isPresented: $showPairing) { PairingSheet(model: model) { showPairing = false } }
    }

    // MARK: No pump, or one with its own screen

    @ViewBuilder private var noPump: some View {
        Section {
            Button("Connect a pump") { showPairing = true }
        } footer: {
            Text("Connect your pump to see glucose and give a bolus.")
        }
        Section {
            PageRow("Backup CGM", .backupCGM, value: model.backupCGMName ?? "Off")
        } footer: {
            Text("Works without a pump, to show glucose only.")
        }
    }

    /// Which rows there are depends on the pump, which says what it is once it connects.
    @ViewBuilder private var waiting: some View {
        header(model.pumpDisplay(now: model.now))
        Section {
            PageRow("Backup CGM", .backupCGM, value: model.backupCGMName ?? "Off")
            PageRow("Pump details", .pumpDetails)
        }
    }

    @ViewBuilder private var reported: some View {
        let display = model.pumpDisplay(now: model.now)
        header(display)
        Section {
            PageRow("Active profile", .profiles, value: model.activeProfileName)
            LabeledContent("Control-IQ", value: display.controlIQText.text)
            LabeledContent("Max bolus", value: display.maxBolus.text)
        } footer: {
            Text("Change these on the pump.")
        }
        Section {
            PageRow("Backup CGM", .backupCGM, value: model.backupCGMName ?? "Off")
            PageRow("Pump details", .pumpDetails)
        }
    }

    // MARK: A pump with no screen of its own

    @ViewBuilder private var managed: some View {
        header(model.pumpDisplay(now: model.now))
        if model.managesInsulin { InsulinSection(model: model) }
        activities
        Section("Pump settings") {
            PageRow("Profiles", .profiles, value: model.activeProfileName)
            if model.offersControlIQSettings {
                PageRow("Control-IQ", .controlIQ, value: controlIQ)
            }
            if model.offersDeliveryLimits {
                PageRow("Limits", .limits, value: limits)
            } else {
                LabeledContent("Limits", value: limits)
            }
            if model.offersQuickBolus {
                PageRow(
                    QuickBolusCopy.title, .buttonBolus,
                    value: model.quickBolusSettings.map(QuickBolusCopy.summary) ?? PumpDisplay.unknown)
            }
            PageRow("Alerts & sounds", .pumpAlertSettings)
        }
        Section {
            if model.managesPumpCGM {
                PageRow("CGM sensor", .cgmSensor, icon: SensorFigure(model.pumpCGMSensor).symbol)
            } else {
                PageRow("Backup CGM", .backupCGM, value: model.backupCGMName ?? "Off")
            }
            if model.offersFindMyPump { beep }
            PageRow("Pump details", .pumpDetails)
        } footer: {
            if let message = FindMyPumpCopy.message(model.findMyPumpResult) {
                Text(message).foregroundStyle(model.findMyPumpResult == .accepted ? Color.secondary : Color.orange)
            }
        }
        // One small read, so the button bolus row says what the pump has at once rather than nothing until its own page
        // has been opened.
        .task { if model.offersQuickBolus { await model.refreshQuickBolusSettings() } }
    }

    private func header(_ display: PumpDisplay) -> some View {
        Section {
            PumpHeader(model: model, display: display)
            if let failure = model.linkFailure {
                Text(PumpMessages.text(failure, wording: model.pumpWording)).font(.footnote).foregroundStyle(.orange)
            } else if !connected, let reason = model.lastDisconnect {
                Text(PumpMessages.text(reason)).font(.footnote).foregroundStyle(.secondary)
            }
        } footer: {
            if model.awaitsPumpModel {
                Text("Its settings show once it connects. Keep your iPhone near it.")
            } else if !connected, model.showsPumpStateCard {
                Text("Greyed-out rows work again when the pump connects. Keep your iPhone near it.")
            }
        }
    }

    private var beep: some View {
        Button(model.findMyPumpLocked ? FindMyPumpCopy.playing : "Beep the pump") {
            Task { await model.findMyPump() }
        }
        .disabled(model.findMyPumpLocked || model.findMyPumpSending || !connected)
    }

    /// Exercise and Sleep, each a switch that shows what the pump reports, then what else changes for a while. A tap sends
    /// the change at once; what it says afterwards comes from the pump's next read. A read too old to count as current
    /// still shows, marked as old and closed.
    @ViewBuilder private var activities: some View {
        Section {
            if model.offersControlIQActivities {
                ForEach(ControlIQSwitch.allCases, id: \.self) { activity in
                    Toggle(isOn: switchBinding(activity)) {
                        Text(
                            model.oldControlIQActivity == nil
                                ? ControlIQActivityCopy.name(activity) : ControlIQActivityCopy.old(activity))
                        if let status = model.controlIQFocusStatus(activity) { Text(status) }
                    }
                    .disabled(switching || !model.canSwitchControlIQActivity)
                }
            }
            if model.offersSleepSchedules {
                PageRow("Sleep schedules", .sleepSchedules, value: model.sleepSchedulesSummary)
                    .disabled(!model.canOpenSleepSchedules)
            }
            if model.offersTempBasal {
                PageRow("Temp rate", .tempRate, value: tempRateValue).disabled(!model.canOpenTempBasal)
            }
            // The cartridge steps stop and resume insulin, so the row needs that too.
            if model.managesInsulin, model.managesCartridge {
                PageRow(PumpTherapyCopy.changeTitle, .cartridge).disabled(!connected)
            }
        } footer: {
            if let why = closed { Text(why) }
        }
        // A reason the switches closed for replaces the last result, unless that result is a change the pump may not
        // have made and no read has settled yet: that warning stays until one has.
        .onChange(of: model.controlIQActivitiesClosed) { _, closed in
            if closed != nil, model.controlIQWriteSettled { lastPress = nil }
        }
        .onChange(of: model.controlIQWriteSettled) { _, settled in
            if settled, !switching, model.controlIQActivitiesClosed != nil { lastPress = nil }
        }
    }

    /// Why something in the section is closed while the pump is connected, or how the last press went. Not connected, the
    /// line under the header says it for all of them.
    private var closed: String? {
        if model.offersControlIQActivities, let note = model.controlIQActivitiesNote(after: lastPress) { return note }
        guard connected else { return nil }
        if model.offersSleepSchedules, let why = model.sleepSchedulesClosed { return SleepScheduleCopy.closed(why) }
        guard model.offersTempBasal, !model.canOpenTempBasal else { return nil }
        if model.pump.profile == nil { return TempBasalCopy.needsProfile }
        if (model.pump.alerts?.value ?? []).contains(where: \.isMalfunction) { return TempBasalCopy.malfunction }
        return model.insulinStopped ? TempBasalCopy.resumeFirst : nil
    }

    private func switchBinding(_ activity: ControlIQSwitch) -> Binding<Bool> {
        Binding(
            get: { model.controlIQSwitchIsOn(activity) },
            set: { on in
                switching = true
                lastPress = nil
                Task {
                    let result = await model.setControlIQActivity(activity, on: on)
                    lastPress = ControlIQActivityPress(activity, on: on, result: result)
                    switching = false
                }
            })
    }

    /// On with its percent, off, or the last one known marked as old.
    private var tempRateValue: String {
        switch model.tempRateState {
        case .running(let rate): return "\(TempBasalCopy.running), \(rate.percent)%"
        case .runningRateNotRead(let last): return TempBasalCopy.onRateNotRead(last?.percent)
        case .none: return TempBasalCopy.off
        case .unknown(let last): return TempBasalCopy.old(last?.percent)
        }
    }

    private var controlIQ: String {
        guard let settings = model.controlIQSettings else { return PumpDisplay.unknown }
        return settings.enabled ? ControlIQSettingsCopy.on : ControlIQSettingsCopy.off
    }

    private var limits: String {
        let display = model.pumpDisplay(now: model.now)
        return "\(display.maxBolusSetting ?? PumpDisplay.unknown) · \(display.maxBasal ?? PumpDisplay.unknown)"
    }
}

/// The pump at the top of its tab: its picture, name and link, and how much insulin and battery it has left.
private struct PumpHeader: View {
    let model: AppModel
    let display: PumpDisplay
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                link.fixedSize()
                Spacer(minLength: 8)
                levels(.trailing).fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                link
                levels(.leading)
            }
        }
        .padding(.vertical, 4)
    }

    /// The pump's kind. The digits in its Bluetooth name mean nothing here; Pump details has the whole name.
    private var name: String {
        switch model.pairing?.model {
        case .mobi: return "Tandem Mobi"
        case .tslimX2: return PumpModel.tslimX2.displayName
        case .unknown, nil: return model.pairing?.advertisedName ?? "Pump"
        }
    }

    private var link: some View {
        HStack(spacing: 12) {
            // At the largest text sizes the words need the whole width.
            if !textSize.isAccessibilitySize {
                PumpPicture(model.pairing?.model ?? .unknown, size: 44).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                HStack(spacing: 5) {
                    Circle().fill(model.pump.link == .connected ? AppTheme.inRange : Color.gray)
                        .frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(model.linkText)
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func levels(_ alignment: HorizontalAlignment) -> some View {
        let battery = BatteryChargingPresentation.make(
            percent: display.battery?.percent, charging: display.battery?.isCharging == true)
        return VStack(alignment: alignment, spacing: 3) {
            HStack(spacing: 6) {
                StatusFigure.cartridge(level: display.cartridgeFill).symbol.accessibilityHidden(true)
                Text(display.reservoir.text)
            }
            .foregroundStyle(display.reservoirIsLow ? AppTheme.low : .secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reservoir, \(display.reservoir.text)\(display.reservoirIsLow ? ", low" : "")")
            HStack(spacing: 6) {
                Image(systemName: battery.symbolName).accessibilityHidden(true)
                Text(battery.valueText)
            }
            .foregroundStyle(battery.usesLowTint ? AppTheme.low : .secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pump battery, \(battery.valueText)")
        }
        .font(.subheadline)
    }
}

/// Stopping and resuming insulin, for a pump with no screen of its own. Stopped, it says so, with what has to happen
/// first when the pump can't resume yet.
struct InsulinSection: View {
    @Bindable var model: AppModel
    /// What the question asks, fixed when it opens: true to resume, false to stop. A read that lands while it is open can't
    /// turn the user's answer into the other write.
    @State private var asking: Bool?
    @State private var message: String?
    @State private var refusal: ResumeRefusal?

    var body: some View {
        // Not read recently: Stop is still offered, the safe direction, never a resume on an old reading. A stop is never
        // held back by another write under way; a resume is.
        let state = model.insulinState
        Section {
            if state == true {
                VStack(alignment: .leading, spacing: 4) {
                    Label {
                        Text(PumpTherapyCopy.insulinIsStopped)
                    } icon: {
                        StatusFigure.insulinStopped.symbol
                    }
                    .font(.headline).foregroundStyle(AppTheme.low)
                    if let refusal { Text(refusal.message).font(.subheadline) }
                }
                switch refusal {
                case .tubingNotFilled: PageRow(PumpTherapyCopy.fillTubing, .cartridge)
                case .cartridgeNotInstalled: PageRow(PumpTherapyCopy.changeTitle, .cartridge)
                case nil: EmptyView()
                }
            }
            Button(
                state == true ? PumpTherapyCopy.resumeInsulin : PumpTherapyCopy.stopInsulin,
                role: state == true ? nil : .destructive
            ) {
                asking = state ?? false
            }
            .disabled(model.pump.link != .connected || (state == true && model.therapyWriteUnderWay))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if state == nil, model.pump.link == .connected { Text(PumpTherapyCopy.insulinNotRead) }
                // The card already says it is stopped.
                if let message, !(state == true && message == PumpTherapyCopy.stopped) { Text(message) }
            }
        }
        .onChange(of: state) { _, now in if now == false { refusal = nil } }
        .alert(
            asking == true ? PumpTherapyCopy.resumeInsulinQuestion : PumpTherapyCopy.stopInsulinQuestion,
            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking
        ) { resume in
            Button(
                resume ? PumpTherapyCopy.resumeInsulin : PumpTherapyCopy.stopInsulin,
                role: resume ? nil : .destructive
            ) { act(resume: resume) }
            Button("Cancel", role: .cancel) {}
        } message: { resume in
            Text(resume ? PumpTherapyCopy.resumeInsulinMessage : PumpTherapyCopy.stopInsulinMessage)
        }
    }

    private func act(resume: Bool) {
        message = nil
        refusal = nil
        Task {
            if resume {
                let result = await model.resumeInsulin()
                refusal = result.refusal
                message = result.refusal == nil ? result.message : nil
            } else {
                message = await model.stopInsulin()
            }
        }
    }
}

/// Pump › Alerts & sounds: what the pump itself raises and how it sounds, saved on the pump.
struct PumpAlertsHubView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                if model.offersPumpAlerts {
                    PageRow("Pump’s glucose alerts", .pumpCGMAlerts)
                    PageRow("Low insulin & reminders", .pumpReminders)
                    PageRow(PumpSoundsCopy.title, .pumpSounds)
                } else {
                    let display = model.pumpDisplay(now: model.now)
                    LabeledContent("Low insulin alert", value: display.lowInsulinAlert ?? PumpDisplay.unknown)
                    LabeledContent("Auto-Off", value: display.autoOff ?? PumpDisplay.unknown)
                    if let snooze = display.alertSnooze { LabeledContent("Alert snooze", value: snooze) }
                }
            } footer: {
                Text(
                    model.offersPumpAlerts
                        ? "Saved on the pump, so it sounds them with or without this iPhone."
                        : "As the pump last reported them. faBolus doesn’t change them.")
            }
            Section { PageRow("Alerts on this iPhone", .alerts) }
        }
        .navigationTitle("Alerts & sounds")
    }
}

extension AppModel {
    /// The link, in a word or two.
    var linkText: String {
        switch pump.link {
        case .connected: return "Connected"
        case .authenticating: return "Authenticating"
        case .connecting: return "Connecting"
        case .scanning: return "Searching"
        case .disconnected: return "Not connected"
        }
    }

    var activeProfileName: String {
        guard let profile = pump.profile?.value else { return PumpDisplay.unknown }
        return profile.name.isEmpty ? "—" : profile.name
    }

    /// The backup CGM chosen, by name.
    var backupCGMName: String? {
        chosenBackupSourceID.flatMap { id in glucoseSources.descriptors.first { $0.id == id }?.name }
    }
}
