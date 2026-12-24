import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's own CGM alerts, for a pump with no screen of its own: high and low glucose, rising and falling fast,
/// and no sensor readings. Its footer says that these are the pump's, and that the phone's notifications for them are
/// the pump's too, so one turned off here is off on the phone. What shows is what the pump reports, read when the
/// screen opens and again after each save. Each screen edits only what the pump reported since it opened or since its
/// last save (`readSince`), never a reading kept from before.
struct PumpCGMAlertsView: View {
    @Bindable var model: AppModel
    @State private var readSince: Date?

    init(model: AppModel, readSince: Date? = nil) {
        self.model = model
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            Section {
                ForEach(PumpCGMGlucoseAlertKind.allCases, id: \.self) { kind in
                    NavigationLink {
                        CGMGlucoseAlertView(model: model, kind: kind)
                    } label: {
                        LabeledContent(PumpCGMAlertsCopy.glucoseTitle(kind), value: glucoseSummary(kind))
                    }
                }
                ForEach(PumpCGMRateAlertKind.allCases, id: \.self) { kind in
                    NavigationLink {
                        CGMRateAlertView(model: model, kind: kind)
                    } label: {
                        LabeledContent(PumpCGMAlertsCopy.rateTitle(kind), value: rateSummary(kind))
                    }
                }
                NavigationLink {
                    CGMOutOfRangeAlertView(model: model)
                } label: {
                    LabeledContent(PumpCGMAlertsCopy.outOfRangeTitle, value: outOfRangeSummary)
                }
            } footer: {
                Text(
                    "faBolus has no high, low, rate or no-readings alert of its own: turn one off here and neither the pump nor this phone alerts you for it (a backup CGM’s urgent low sounds only while the pump’s sensor readings aren’t coming in). The phone shows these as “\(NotificationBroker.Category.pumpCgmAlert.label)” notifications, unless those or all faBolus alerts are off."
                )
            }
        }
        .navigationTitle("CGM alerts")
        .task { await readCGMAlertsFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readCGMAlertsAgain(on: link, model) }
    }

    private func glucoseSummary(_ kind: PumpCGMGlucoseAlertKind) -> String {
        guard let since = readSince, let alert = model.pumpCGMGlucoseAlerts(readSince: since)?.alert(kind) else {
            return PumpCGMAlertsCopy.notRead
        }
        return PumpCGMAlertsCopy.glucoseSummary(
            enabled: alert.enabled, threshold: glucoseText(alert.thresholdMgdl, model.settings.glucoseUnit),
            repeatMinutes: alert.repeatMinutes)
    }

    private func rateSummary(_ kind: PumpCGMRateAlertKind) -> String {
        guard let since = readSince, let alert = model.pumpCGMRateAlerts(readSince: since)?.alert(kind) else {
            return PumpCGMAlertsCopy.notRead
        }
        return PumpCGMAlertsCopy.rateSummary(
            enabled: alert.enabled, mgdlPerMinute: alert.mgdlPerMinute, unit: model.settings.glucoseUnit)
    }

    private var outOfRangeSummary: String {
        guard let since = readSince, let alert = model.pumpCGMOutOfRangeAlert(readSince: since) else {
            return PumpCGMAlertsCopy.notRead
        }
        return PumpCGMAlertsCopy.outOfRangeSummary(enabled: alert.enabled, minutes: alert.minutes)
    }
}

/// The pump's high or low glucose alert.
struct CGMGlucoseAlertView: View {
    @Bindable var model: AppModel
    let kind: PumpCGMGlucoseAlertKind
    @State private var readSince: Date?
    @State private var enabled: Bool?
    @State private var threshold: Int?
    @State private var repeatMinutes: Int?
    @State private var message: String?
    @State private var working = false

    init(model: AppModel, kind: PumpCGMGlucoseAlertKind, readSince: Date? = nil) {
        self.model = model
        self.kind = kind
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            Section {
                Toggle(
                    PumpCGMAlertsCopy.glucoseTitle(kind), isOn: Binding(get: { shownEnabled }, set: { enabled = $0 }))
                Picker(
                    PumpCGMAlertsCopy.glucoseThresholdLabel(kind),
                    selection: Binding(get: { shownThreshold }, set: { threshold = $0 })
                ) {
                    // The offered values are in mg/dL, each shown in the user's unit.
                    ForEach(thresholdChoices, id: \.self) { Text(glucoseText($0, model.settings.glucoseUnit)).tag($0) }
                }
                .pickerStyle(.navigationLink)
                Picker(
                    PumpCGMAlertsCopy.repeatLabel, selection: Binding(get: { shownRepeat }, set: { repeatMinutes = $0 })
                ) {
                    ForEach(repeatChoices, id: \.self) { Text(PumpCGMAlertsCopy.repeatText($0)).tag($0) }
                }
                Button(PumpCGMAlertsCopy.save) { save() }
                    .disabled(working || !changed || !model.canEditPumpAlerts)
            } footer: {
                Text(read == nil ? PumpCGMAlertsCopy.notRead : PumpCGMAlertsCopy.glucoseFooter(kind))
            }
            // Nothing is edited until the pump's own values are in: a default shown as the pump's would be saved.
            .disabled(read == nil)
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpCGMAlertsCopy.glucoseTitle(kind))
        .task { await readCGMAlertsFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readCGMAlertsAgain(on: link, model) }
    }

    private var alerts: PumpCGMGlucoseAlerts? { readSince.flatMap { model.pumpCGMGlucoseAlerts(readSince: $0) } }
    private var read: PumpCGMGlucoseAlert? { alerts?.alert(kind) }
    private var shownEnabled: Bool { enabled ?? read?.enabled ?? false }
    private var shownThreshold: Int { threshold ?? read?.thresholdMgdl ?? kind.defaultMgdl }
    private var shownRepeat: Int { repeatMinutes ?? read?.repeatMinutes ?? 0 }

    /// Every whole mg/dL in the offered range. A level the pump holds outside it is listed too, so it shows as it is;
    /// it can only be kept, never chosen anew.
    private var thresholdChoices: [Int] { withHeld(Array(kind.thresholdRange), read?.thresholdMgdl) }
    /// The repeat choices, without 90 minutes, which isn't offered. A repeat the pump holds off that list is listed
    /// too, so it shows as it is.
    private var repeatChoices: [Int] { withHeld(PumpCGMAlertRules.repeatChoices, read?.repeatMinutes) }

    private var changed: Bool {
        guard let alerts else { return false }
        return PumpCGMGlucoseAlertChange(
            kind: kind, enabled: shownEnabled, thresholdMgdl: shownThreshold, repeatMinutes: shownRepeat,
            current: alerts) != nil
    }

    private func save() {
        guard let since = readSince else { return }
        working = true
        message = nil
        Task {
            let result = await model.saveCGMGlucoseAlert(
                kind, enabled: shownEnabled, thresholdMgdl: shownThreshold, repeatMinutes: shownRepeat,
                readSince: since)
            defer { working = false }
            message = result.message
            // Nothing was sent: the choices stay, to save once what held them back is over.
            guard result.sent else { return }
            // What shows next is the pump's own read after the save, whatever it answered.
            enabled = nil
            threshold = nil
            repeatMinutes = nil
            await readCGMAlertsAfterSave($readSince, model)
        }
    }
}

/// The pump's rising fast or falling fast alert.
struct CGMRateAlertView: View {
    @Bindable var model: AppModel
    let kind: PumpCGMRateAlertKind
    @State private var readSince: Date?
    @State private var enabled: Bool?
    @State private var rate: Int?
    @State private var message: String?
    @State private var working = false

    init(model: AppModel, kind: PumpCGMRateAlertKind, readSince: Date? = nil) {
        self.model = model
        self.kind = kind
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            Section {
                Toggle(PumpCGMAlertsCopy.rateTitle(kind), isOn: Binding(get: { shownEnabled }, set: { enabled = $0 }))
                Picker(PumpCGMAlertsCopy.rateLabel, selection: Binding(get: { shownRate }, set: { rate = $0 })) {
                    ForEach(rateChoices, id: \.self) {
                        Text(PumpCGMAlertsCopy.rateText($0, unit: model.settings.glucoseUnit)).tag($0)
                    }
                }
                Button(PumpCGMAlertsCopy.save) { save() }
                    .disabled(working || !changed || !model.canEditPumpAlerts)
            } footer: {
                Text(read == nil ? PumpCGMAlertsCopy.notRead : PumpCGMAlertsCopy.rateFooter(kind))
            }
            .disabled(read == nil)
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpCGMAlertsCopy.rateTitle(kind))
        .task { await readCGMAlertsFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readCGMAlertsAgain(on: link, model) }
    }

    private var alerts: PumpCGMRateAlerts? { readSince.flatMap { model.pumpCGMRateAlerts(readSince: $0) } }
    private var read: PumpCGMRateAlert? { alerts?.alert(kind) }
    private var shownEnabled: Bool { enabled ?? read?.enabled ?? false }
    private var shownRate: Int { rate ?? read?.mgdlPerMinute ?? PumpCGMAlertRules.rateChoices.last ?? 3 }
    private var rateChoices: [Int] { withHeld(PumpCGMAlertRules.rateChoices, read?.mgdlPerMinute) }

    private var changed: Bool {
        guard let alerts else { return false }
        return PumpCGMRateAlertChange(kind: kind, enabled: shownEnabled, mgdlPerMinute: shownRate, current: alerts)
            != nil
    }

    private func save() {
        guard let since = readSince else { return }
        working = true
        message = nil
        Task {
            let result = await model.saveCGMRateAlert(
                kind, enabled: shownEnabled, mgdlPerMinute: shownRate, readSince: since)
            defer { working = false }
            message = result.message
            // Nothing was sent: the choices stay, to save once what held them back is over.
            guard result.sent else { return }
            enabled = nil
            rate = nil
            await readCGMAlertsAfterSave($readSince, model)
        }
    }
}

/// The pump's alert for no readings from the sensor. Turning it off asks first.
struct CGMOutOfRangeAlertView: View {
    @Bindable var model: AppModel
    @State private var readSince: Date?
    @State private var enabled: Bool?
    @State private var minutes: Int?
    @State private var askingOff = false
    /// The user said yes to turning it off; the save says so, and the model sends a turn-off only with it.
    @State private var confirmedOff = false
    @State private var message: String?
    @State private var working = false

    init(model: AppModel, readSince: Date? = nil) {
        self.model = model
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            Section {
                Toggle(
                    PumpCGMAlertsCopy.outOfRangeTitle,
                    isOn: Binding(
                        get: { shownEnabled },
                        set: { turnedOn in
                            if turnedOn {
                                enabled = true
                                confirmedOff = false
                            } else {
                                askingOff = true
                            }
                        })
                )
                // Every minute from 20 to 200, on hour and minute wheels. A wait the pump holds outside that shows as
                // it is until a wheel moves it.
                DurationWheels(
                    title: PumpCGMAlertsCopy.outOfRangeLabel, range: PumpCGMAlertRules.outOfRangeMinutesRange,
                    minutes: Binding(get: { shownMinutes }, set: { minutes = $0 }))
                Button(PumpCGMAlertsCopy.save) { save() }
                    .disabled(working || !changed || !model.canEditPumpAlerts)
            } footer: {
                Text(read == nil ? PumpCGMAlertsCopy.notRead : PumpCGMAlertsCopy.outOfRangeFooter)
            }
            .disabled(read == nil)
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpCGMAlertsCopy.outOfRangeTitle)
        .task { await readCGMAlertsFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readCGMAlertsAgain(on: link, model) }
        .confirmationDialog(
            PumpCGMAlertsCopy.outOfRangeOffQuestion, isPresented: $askingOff, titleVisibility: .visible
        ) {
            Button(PumpCGMAlertsCopy.turnOff, role: .destructive) {
                enabled = false
                confirmedOff = true
            }
            Button(PumpCGMAlertsCopy.keepOn, role: .cancel) {}
        } message: {
            Text(PumpCGMAlertsCopy.outOfRangeOffDetail)
        }
    }

    private var read: PumpCGMOutOfRangeAlert? { readSince.flatMap { model.pumpCGMOutOfRangeAlert(readSince: $0) } }
    private var shownEnabled: Bool { enabled ?? read?.enabled ?? false }
    private var shownMinutes: Int { minutes ?? read?.minutes ?? PumpCGMAlertRules.defaultOutOfRangeMinutes }

    private var changed: Bool {
        guard let read else { return false }
        return PumpCGMOutOfRangeChange(enabled: shownEnabled, minutes: shownMinutes, current: read) != nil
    }

    private func save() {
        guard let since = readSince else { return }
        working = true
        message = nil
        Task {
            let result = await model.saveCGMOutOfRangeAlert(
                enabled: shownEnabled, minutes: shownMinutes, confirmedOff: confirmedOff, readSince: since)
            defer { working = false }
            message = result.message
            // Nothing was sent: the choices stay, to save once what held them back is over.
            guard result.sent else { return }
            enabled = nil
            minutes = nil
            confirmedOff = false
            await readCGMAlertsAfterSave($readSince, model)
        }
    }
}

/// Starts a screen's read: only what the pump reports from now on counts, unless the screen was given an earlier
/// time to count from.
@MainActor
private func readCGMAlertsFromNow(_ readSince: Binding<Date?>, _ model: AppModel) async {
    if readSince.wrappedValue == nil { readSince.wrappedValue = model.now }
    await model.refreshPumpCGMAlerts()
}

/// After a save, only a read from then on counts, and one is asked for: the save's own read-back may already be
/// in, or nothing may have been sent to bring one. Until it lands the screen says the pump isn't read, rather
/// than showing the values from before the save under the pump's answer.
@MainActor
private func readCGMAlertsAfterSave(_ readSince: Binding<Date?>, _ model: AppModel) async {
    readSince.wrappedValue = model.now
    await model.refreshPumpCGMAlerts()
}

/// Reads again once the pump reconnects, so a screen whose read was lost to a drop fills in.
@MainActor
private func readCGMAlertsAgain(on link: PumpLinkState, _ model: AppModel) {
    guard link == .connected else { return }
    Task { await model.refreshPumpCGMAlerts() }
}

/// `choices`, with the pump's own value added in order when it isn't one of them.
private func withHeld(_ choices: [Int], _ held: Int?) -> [Int] {
    guard let held, !choices.contains(held) else { return choices }
    return (choices + [held]).sorted()
}

private func glucoseText(_ mgdl: Int, _ unit: GlucoseUnit) -> String { "\(unit.format(mgdl: mgdl)) mg/dL" }
