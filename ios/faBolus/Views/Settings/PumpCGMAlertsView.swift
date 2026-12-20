import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's own CGM alerts, for a pump with no screen of its own, following Tandem's Mobi app's CGM Alerts
/// screens: high and low glucose, rising and falling fast, and no sensor readings. The screen says first that these
/// are the pump's, and that the phone's notifications for them are the pump's too, so one turned off here is off on
/// the phone. What shows is what the pump reports, read when the screen opens and again after each save.
struct PumpCGMAlertsView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section { Text(PumpCGMAlertsCopy.footer).font(.footnote).foregroundStyle(.secondary) }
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
            }
        }
        .navigationTitle(PumpCGMAlertsCopy.title)
        .task { await model.refreshPumpCGMAlerts() }
    }

    private func glucoseSummary(_ kind: PumpCGMGlucoseAlertKind) -> String {
        guard let alert = model.pumpCGMGlucoseAlerts?.alert(kind) else { return PumpCGMAlertsCopy.notRead }
        return PumpCGMAlertsCopy.glucoseSummary(
            enabled: alert.enabled, threshold: glucoseText(alert.thresholdMgdl, model.settings.glucoseUnit),
            repeatMinutes: alert.repeatMinutes)
    }

    private func rateSummary(_ kind: PumpCGMRateAlertKind) -> String {
        guard let alert = model.pumpCGMRateAlerts?.alert(kind) else { return PumpCGMAlertsCopy.notRead }
        return PumpCGMAlertsCopy.rateSummary(
            enabled: alert.enabled, mgdlPerMinute: alert.mgdlPerMinute, unit: model.settings.glucoseUnit)
    }

    private var outOfRangeSummary: String {
        guard let alert = model.pumpCGMOutOfRangeAlert else { return PumpCGMAlertsCopy.notRead }
        return PumpCGMAlertsCopy.outOfRangeSummary(enabled: alert.enabled, minutes: alert.minutes)
    }
}

/// The pump's high or low glucose alert.
struct CGMGlucoseAlertView: View {
    @Bindable var model: AppModel
    let kind: PumpCGMGlucoseAlertKind
    @State private var enabled: Bool?
    @State private var threshold: Int?
    @State private var repeatMinutes: Int?
    @State private var message: String?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                Toggle(
                    PumpCGMAlertsCopy.glucoseTitle(kind), isOn: Binding(get: { shownEnabled }, set: { enabled = $0 }))
                Picker(
                    PumpCGMAlertsCopy.glucoseThresholdLabel(kind),
                    selection: Binding(get: { shownThreshold }, set: { threshold = $0 })
                ) {
                    // Tandem's mg/dL values, each shown in the user's unit, so every choice is one its app could
                    // send.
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
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpCGMAlertsCopy.glucoseTitle(kind))
        .task { await model.refreshPumpCGMAlerts() }
    }

    private var read: PumpCGMGlucoseAlert? { model.pumpCGMGlucoseAlerts?.alert(kind) }
    private var shownEnabled: Bool { enabled ?? read?.enabled ?? false }
    private var shownThreshold: Int { threshold ?? read?.thresholdMgdl ?? kind.defaultMgdl }
    private var shownRepeat: Int { repeatMinutes ?? read?.repeatMinutes ?? 0 }

    /// Every whole mg/dL in Tandem's range. A level the pump holds outside it is listed too, so it shows as it is;
    /// it can only be kept, never chosen anew.
    private var thresholdChoices: [Int] { withHeld(Array(kind.thresholdRange), read?.thresholdMgdl) }
    /// Tandem's repeat choices, without the 90 minutes its app never offers. A repeat the pump holds off that list
    /// is listed too, so it shows as it is.
    private var repeatChoices: [Int] { withHeld(PumpCGMAlertRules.repeatChoices, read?.repeatMinutes) }

    private var changed: Bool {
        read != nil
            && PumpCGMGlucoseAlertChange(
                kind: kind, enabled: shownEnabled, thresholdMgdl: shownThreshold, repeatMinutes: shownRepeat,
                current: model.pumpCGMGlucoseAlerts) != nil
    }

    private func save() {
        working = true
        message = nil
        Task {
            let result = await model.saveCGMGlucoseAlert(
                kind, enabled: shownEnabled, thresholdMgdl: shownThreshold, repeatMinutes: shownRepeat)
            message = result.message
            // What shows next is the pump's own read, whatever it answered.
            enabled = nil
            threshold = nil
            repeatMinutes = nil
            working = false
        }
    }
}

/// The pump's rising fast or falling fast alert.
struct CGMRateAlertView: View {
    @Bindable var model: AppModel
    let kind: PumpCGMRateAlertKind
    @State private var enabled: Bool?
    @State private var rate: Int?
    @State private var message: String?
    @State private var working = false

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
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpCGMAlertsCopy.rateTitle(kind))
        .task { await model.refreshPumpCGMAlerts() }
    }

    private var read: PumpCGMRateAlert? { model.pumpCGMRateAlerts?.alert(kind) }
    private var shownEnabled: Bool { enabled ?? read?.enabled ?? false }
    private var shownRate: Int { rate ?? read?.mgdlPerMinute ?? PumpCGMAlertRules.rateChoices.last ?? 3 }
    private var rateChoices: [Int] { withHeld(PumpCGMAlertRules.rateChoices, read?.mgdlPerMinute) }

    private var changed: Bool {
        read != nil
            && PumpCGMRateAlertChange(
                kind: kind, enabled: shownEnabled, mgdlPerMinute: shownRate, current: model.pumpCGMRateAlerts) != nil
    }

    private func save() {
        working = true
        message = nil
        Task {
            let result = await model.saveCGMRateAlert(kind, enabled: shownEnabled, mgdlPerMinute: shownRate)
            message = result.message
            enabled = nil
            rate = nil
            working = false
        }
    }
}

/// The pump's alert for no readings from the sensor. Turning it off asks first, as Tandem's Mobi app asks.
struct CGMOutOfRangeAlertView: View {
    @Bindable var model: AppModel
    @State private var enabled: Bool?
    @State private var minutes: Int?
    @State private var askingOff = false
    /// The user said yes to turning it off; the save says so, and the model sends a turn-off only with it.
    @State private var confirmedOff = false
    @State private var message: String?
    @State private var working = false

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
                // Every minute from 20 to 200, on hour and minute wheels, as Tandem's Mobi app picks it. A wait the
                // pump holds outside that shows as it is until a wheel moves it.
                DurationWheels(
                    title: PumpCGMAlertsCopy.outOfRangeLabel, range: PumpCGMAlertRules.outOfRangeMinutesRange,
                    minutes: Binding(get: { shownMinutes }, set: { minutes = $0 }))
                Button(PumpCGMAlertsCopy.save) { save() }
                    .disabled(working || !changed || !model.canEditPumpAlerts)
            } footer: {
                Text(read == nil ? PumpCGMAlertsCopy.notRead : PumpCGMAlertsCopy.outOfRangeFooter)
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpCGMAlertsCopy.outOfRangeTitle)
        .task { await model.refreshPumpCGMAlerts() }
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

    private var read: PumpCGMOutOfRangeAlert? { model.pumpCGMOutOfRangeAlert }
    private var shownEnabled: Bool { enabled ?? read?.enabled ?? false }
    private var shownMinutes: Int { minutes ?? read?.minutes ?? PumpCGMAlertRules.defaultOutOfRangeMinutes }

    private var changed: Bool {
        read != nil && PumpCGMOutOfRangeChange(enabled: shownEnabled, minutes: shownMinutes, current: read) != nil
    }

    private func save() {
        working = true
        message = nil
        Task {
            let result = await model.saveCGMOutOfRangeAlert(
                enabled: shownEnabled, minutes: shownMinutes, confirmedOff: confirmedOff)
            message = result.message
            enabled = nil
            minutes = nil
            confirmedOff = false
            working = false
        }
    }
}

/// `choices`, with the pump's own value added in order when it isn't one of them.
private func withHeld(_ choices: [Int], _ held: Int?) -> [Int] {
    guard let held, !choices.contains(held) else { return choices }
    return (choices + [held]).sorted()
}

private func glucoseText(_ mgdl: Int, _ unit: GlucoseUnit) -> String { "\(unit.format(mgdl: mgdl)) mg/dL" }
