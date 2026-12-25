import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's delivery limits, for a pump with no screen of its own: the max bolus (1 to 25 whole units) and the
/// basal limit (0.2 to 15 U/hr), saved together, the basal limit first. Every profile is read while the screen is
/// open, as no basal limit below a profile's rate is sent. A value the user hasn't touched follows what the pump
/// reports.
struct DeliveryLimitsView: View {
    @Bindable var model: AppModel
    @State private var maxBolus: Int?
    @State private var basalLimit = ""
    @State private var maxBolusEdited = false
    @State private var basalLimitEdited = false
    @State private var note: String?
    @State private var working = false

    /// The fields start at what the pump last reported.
    init(model: AppModel) {
        _model = Bindable(wrappedValue: model)
        _maxBolus = State(initialValue: Self.pickable(model.maxBolusLimitMilliunits))
        _basalLimit = State(initialValue: Self.text(model.basalLimitMilliunits))
    }

    var body: some View {
        Form {
            Section {
                Picker(DeliveryLimitsCopy.maxBolus, selection: maxBolusSelection) {
                    if maxBolus == nil { Text(DeliveryLimitsCopy.notRead).tag(Int?.none) }
                    ForEach(Array(DeliveryLimits.maxBolusUnitsRange), id: \.self) { units in
                        Text("\(units) \(DeliveryLimitsCopy.units)").tag(Int?.some(units))
                    }
                }
            } footer: {
                Text(DeliveryLimitsCopy.maxBolusHelp)
            }
            Section {
                LabeledContent(DeliveryLimitsCopy.basalLimit) {
                    HStack(spacing: 4) {
                        TextField(DeliveryLimitsCopy.notRead, text: basalLimitText)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        Text(DeliveryLimitsCopy.unitsPerHour).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(DeliveryLimitsCopy.basalLimitHelp)
                    if let highest = model.highestProfileBasalMilliunits {
                        Text(DeliveryLimitsCopy.highestProfileBasal(highest))
                    } else if model.personalProfiles == nil {
                        Text(DeliveryLimitsCopy.readingProfiles)
                    }
                    if let entryProblem { Text(entryProblem) }
                }
            }
            Section {
                Button(DeliveryLimitsCopy.save) { save() }
                    .disabled(working || change == nil || change?.isEmpty == true || model.pump.link != .connected)
            }
            if let note {
                Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Limits")
        .asksBeforeLeaving(unsaved: !working && (maxBolusEdited || basalLimitEdited) && change?.isEmpty != true)
        .onChange(of: model.maxBolusLimitMilliunits) { _, now in if !maxBolusEdited { maxBolus = Self.pickable(now) } }
        .onChange(of: model.basalLimitMilliunits) { _, now in if !basalLimitEdited { basalLimit = Self.text(now) } }
        .watchingProfiles(model)
    }

    // MARK: Fields

    private var maxBolusSelection: Binding<Int?> {
        Binding(
            get: { maxBolus },
            set: {
                maxBolus = $0
                maxBolusEdited = true
            })
    }

    private var basalLimitText: Binding<String> {
        Binding(
            get: { basalLimit },
            set: {
                basalLimit = $0
                basalLimitEdited = true
            })
    }

    /// The basal limit as typed, as milliunits: nil when the field is empty, and a failed entry when it holds
    /// something the screen doesn't take.
    private var enteredBasalLimit: (ok: Bool, milliunits: Int?) {
        let typed = basalLimit.trimmingCharacters(in: .whitespaces)
        if typed.isEmpty { return (true, nil) }
        let milliunits = DeliveryLimits.basalLimitMilliunits(typed)
        return (milliunits != nil, milliunits)
    }

    private var entryProblem: String? {
        enteredBasalLimit.ok ? nil : DeliveryLimitsCopy.refusal(.basalLimitOutOfRange)
    }

    /// What a save would change from what the pump last reported; nil while an entry isn't one the screen takes.
    private var change: DeliveryLimitsChange? {
        let basal = enteredBasalLimit
        guard basal.ok else { return nil }
        return DeliveryLimitsChange(
            maxBolusUnits: maxBolus, basalLimitMilliunits: basal.milliunits,
            pumpMaxBolusMilliunits: model.maxBolusLimitMilliunits,
            pumpBasalLimitMilliunits: model.basalLimitMilliunits)
    }

    /// The pump's max bolus, when it is a whole number of units the picker offers; otherwise none is picked, and
    /// none is sent until one is.
    private static func pickable(_ milliunits: Int?) -> Int? {
        guard let milliunits, milliunits % 1000 == 0, DeliveryLimits.maxBolusUnitsRange.contains(milliunits / 1000)
        else { return nil }
        return milliunits / 1000
    }

    private static func text(_ milliunits: Int?) -> String { milliunits.map(PersonalProfiles.basalText) ?? "" }

    // MARK: Saving

    private func save() {
        guard let change, !change.isEmpty else { return }
        working = true
        note = nil
        Task {
            let result = await model.saveDeliveryLimits(change)
            note = result.message
            working = false
            // Once a write reached the pump, whatever it answered, the fields go back to what the pump reports,
            // read after each write (the app's own copy can lag them), so a value it didn't take isn't left
            // looking saved. One whose read didn't come back shows as not read until it does. A save stopped before
            // sending keeps the entry to correct.
            guard result.sent else { return }
            maxBolusEdited = false
            basalLimitEdited = false
            maxBolus = Self.pickable(result.maxBolusMilliunits ?? model.maxBolusLimitMilliunits)
            basalLimit = Self.text(result.basalLimitMilliunits ?? model.basalLimitMilliunits)
        }
    }
}
