import PhoneApp
import SwiftUI
import faBolusCore

/// Control-IQ's settings, for a pump with no screen of its own: the switch, and while it is on the weight (20 to 440
/// whole pounds, kilograms shown beside) and total daily insulin (5 to 200 whole units), saved together. Turning it
/// on needs a complete active profile, so every profile is read while the screen is open; turning off a Control-IQ
/// the pump has on asks first. Nothing is sent until Save. A value the user hasn't touched follows what the pump
/// reports.
struct ControlIQSettingsView: View {
    @Bindable var model: AppModel
    @State private var enabled: Bool
    @State private var weight: String
    @State private var totalDailyInsulin: String
    @State private var edited = false
    @State private var confirmingOff = false
    @State private var profileProblem: String?
    @State private var note: String?
    @State private var working = false
    /// The settings read after the last save, until the app's copy, which can lag them, next changes.
    @State private var readAfterSave: ControlIQSettings?

    /// The pump's settings, as last read: what a save is worked out from.
    private var pump: ControlIQSettings? { readAfterSave ?? model.controlIQSettings }

    /// The fields start at what the pump last reported.
    init(model: AppModel) {
        _model = Bindable(wrappedValue: model)
        let pump = model.controlIQSettings
        _enabled = State(initialValue: pump?.enabled ?? model.controlIQOn)
        _weight = State(initialValue: pump?.weightPounds.map(String.init) ?? "")
        _totalDailyInsulin = State(initialValue: pump?.totalDailyInsulinUnits.map(String.init) ?? "")
    }

    var body: some View {
        Form {
            Section {
                Toggle(ControlIQSettingsCopy.toggle, isOn: switchBinding)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !enabled { Text(ControlIQSettingsCopy.offHelp) }
                    if let profileProblem { Text(profileProblem) }
                }
            }
            if enabled {
                Section {
                    LabeledContent(ControlIQSettingsCopy.weight) {
                        HStack(spacing: 4) {
                            TextField(ControlIQSettingsCopy.notSet, text: field($weight))
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            Text(ControlIQSettingsCopy.pounds).foregroundStyle(.secondary)
                        }
                    }
                    if let pounds = enteredWeight, ControlIQ.weightPoundsRange.contains(pounds) {
                        Text(ControlIQSettingsCopy.kilograms(pounds: pounds))
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    LabeledContent(ControlIQSettingsCopy.totalDailyInsulin) {
                        HStack(spacing: 4) {
                            TextField(ControlIQSettingsCopy.notSet, text: field($totalDailyInsulin))
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            Text(ControlIQSettingsCopy.units).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ControlIQSettingsCopy.valuesHelp)
                        if let entryProblem { Text(entryProblem) }
                    }
                }
            }
            Section {
                Button(ControlIQSettingsCopy.save) { save() }
                    .disabled(working || change == nil || change?.isEmpty == true || model.pump.link != .connected)
            }
            if let note {
                Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Control-IQ")
        .asksBeforeLeaving(unsaved: !working && edited && change?.isEmpty != true)
        .alert(ControlIQSettingsCopy.turnOffTitle, isPresented: $confirmingOff) {
            Button(ControlIQSettingsCopy.turnOff, role: .destructive) {
                enabled = false
                edited = true
            }
            Button(ControlIQSettingsCopy.keepOn, role: .cancel) {}
        } message: {
            Text(ControlIQSettingsCopy.turnOffMessage)
        }
        .onChange(of: model.controlIQSettings) { _, _ in
            readAfterSave = nil
            if !edited { followPump() }
        }
        .watchingProfiles(model)
    }

    // MARK: Fields

    /// Turning on is held back while the active profile is known to be incomplete; turning off asks first. Profiles
    /// not read yet don't hold it back here: the save checks them again, read fresh, and sends nothing over an
    /// incomplete one.
    private var switchBinding: Binding<Bool> {
        Binding(
            get: { enabled },
            set: { on in
                profileProblem = nil
                if on {
                    guard model.activeProfileCompleteForControlIQ != false else {
                        profileProblem = ControlIQSettingsCopy.refusal(.activeProfileIncomplete)
                        return
                    }
                    enabled = true
                    edited = true
                } else if pump?.enabled ?? model.controlIQOn {
                    confirmingOff = true
                } else {
                    // On only on this screen, never on the pump: nothing to ask about.
                    enabled = false
                }
            })
    }

    private func field(_ text: Binding<String>) -> Binding<String> {
        Binding(
            get: { text.wrappedValue },
            set: {
                text.wrappedValue = $0
                edited = true
            })
    }

    private var enteredWeight: Int? { ControlIQ.wholeNumber(weight) }
    private var enteredTotal: Int? { ControlIQ.wholeNumber(totalDailyInsulin) }

    /// What's wrong with the entries, if anything, once both are filled in.
    private var entryProblem: String? {
        guard !weight.isEmpty, !totalDailyInsulin.isEmpty else { return nil }
        guard let pounds = enteredWeight, ControlIQ.weightPoundsRange.contains(pounds) else {
            return ControlIQSettingsCopy.refusal(.weightOutOfRange)
        }
        guard let total = enteredTotal, ControlIQ.totalDailyInsulinRange.contains(total) else {
            return ControlIQSettingsCopy.refusal(.totalDailyInsulinOutOfRange)
        }
        return nil
    }

    /// What a save would send, with the mask from what the pump last reported; nil while an entry is missing or out
    /// of range. Both values go with every save. Off, the fields are hidden: only the switch is named, with the
    /// pump's own values, so a pump that holds no weight or total can still be turned off. Nothing is turned off
    /// before the pump's settings are read.
    private var change: ControlIQSettingsChange? {
        guard enabled else { return pump.map(ControlIQSettingsChange.init(turningOff:)) }
        guard let pounds = enteredWeight, ControlIQ.weightPoundsRange.contains(pounds), let total = enteredTotal,
            ControlIQ.totalDailyInsulinRange.contains(total)
        else { return nil }
        return ControlIQSettingsChange(
            enabled: enabled, weightPounds: pounds, totalDailyInsulinUnits: total, pump: pump)
    }

    /// The fields go back to the pump's settings.
    private func followPump() {
        enabled = pump?.enabled ?? model.controlIQOn
        weight = pump?.weightPounds.map(String.init) ?? ""
        totalDailyInsulin = pump?.totalDailyInsulinUnits.map(String.init) ?? ""
    }

    // MARK: Saving

    private func save() {
        guard let change, !change.isEmpty else { return }
        working = true
        note = nil
        profileProblem = nil
        Task {
            let result = await model.saveControlIQSettings(change)
            note = result.message
            working = false
            // Once the write reached the pump, whatever it answered, the screen goes back to what the pump reports,
            // read after the write, so a value it didn't take isn't left looking saved. A save stopped before
            // sending keeps the entry to correct.
            guard result.sent else { return }
            edited = false
            readAfterSave = result.settings == model.controlIQSettings ? nil : result.settings
            followPump()
        }
    }
}
