import PhoneApp
import SwiftUI
import faBolusCore

/// The pump button's quick bolus, for a pump with no screen of its own: the switch, and while it is on whether each
/// press adds units or grams of carbs and how many (0.5, 1, 2 or 5 U; 2, 5, 10 or 15 g). Grams need a carb ratio in
/// the segment of the active profile running now, so every profile is read while the screen is open. The settings are
/// read as the screen opens and on the pump's global settings notice, and nothing is sent until Save; a value the
/// user hasn't touched follows what the pump reports, and one they have is never overwritten. Dose path: these
/// settings let the pump's button give a bolus.
struct QuickBolusView: View {
    @Bindable var model: AppModel
    @State private var enabled = false
    @State private var increment = QuickBolusIncrement.units
    @State private var unitsStep = QuickBolus.unitsChoicesMilliunits[0]
    @State private var carbsStep = QuickBolus.carbsChoicesMilligrams[0]
    /// The values the user has changed since the screen last followed the pump: a new report leaves them be.
    @State private var touched: QuickBolusChange.Fields = []
    @State private var readFailed = false
    @State private var note: String?
    @State private var working = false
    /// Only a report from this time on is shown and edited: set as the screen opens and as a save starts.
    @State private var readSince: Date?

    /// The fields start at the pump's report once one comes in after the screen opened (`readSince`).
    init(model: AppModel, readSince: Date? = nil) {
        _model = Bindable(wrappedValue: model)
        _readSince = State(initialValue: readSince)
        if let since = readSince, let pump = model.quickBolusSettings(readSince: since) {
            _enabled = State(initialValue: pump.enabled)
            _increment = State(initialValue: pump.increment)
            _unitsStep = State(initialValue: pump.unitsIncrementMilliunits)
            _carbsStep = State(initialValue: pump.carbsIncrementMilligrams)
        }
    }

    /// What the pump reported since `readSince`; nil before such a report.
    private var pump: QuickBolusSettings? { readSince.flatMap { model.quickBolusSettings(readSince: $0) } }

    var body: some View {
        Form {
            if pump == nil {
                Section {
                    Text(readFailed ? QuickBolusCopy.readFailed : QuickBolusCopy.reading)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section {
                    Toggle(QuickBolusCopy.toggle, isOn: edit($enabled, .enabled))
                } footer: {
                    Text(QuickBolusCopy.offHelp)
                }
                if enabled {
                    Section {
                        Picker(QuickBolusCopy.stepType, selection: edit($increment, .increment)) {
                            ForEach(QuickBolusIncrement.allCases, id: \.self) {
                                Text(QuickBolusCopy.typeName($0)).tag($0)
                            }
                        }
                        switch increment {
                        case .units:
                            Picker(QuickBolusCopy.step, selection: edit($unitsStep, .unitsStep)) {
                                ForEach(QuickBolus.choices(.units, holding: pump), id: \.self) {
                                    Text(QuickBolus.choiceText(.units, $0)).tag($0)
                                }
                            }
                        case .grams:
                            Picker(QuickBolusCopy.step, selection: edit($carbsStep, .carbsStep)) {
                                ForEach(QuickBolus.choices(.grams, holding: pump), id: \.self) {
                                    Text(QuickBolus.choiceText(.grams, $0)).tag($0)
                                }
                            }
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(increment == .units ? QuickBolusCopy.unitsHelp : QuickBolusCopy.gramsHelp)
                            if let carbRatioProblem { Text(carbRatioProblem) }
                        }
                    }
                }
                Section {
                    Button(QuickBolusCopy.save) { save() }
                        .disabled(
                            working || change?.isEmpty != false || carbRatioProblem != nil || heldStepProblem != nil
                                || model.pump.link != .connected)
                } footer: {
                    if let heldStepProblem { Text(heldStepProblem) }
                }
            }
            if let note {
                Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(QuickBolusCopy.title)
        .asksBeforeLeaving(unsaved: !working && !touched.isEmpty && change?.isEmpty == false)
        .task {
            if readSince == nil { readSince = model.now }
            readFailed = !(await model.refreshQuickBolusSettings())
        }
        .onChange(of: pump) { _, _ in pumpReported() }
        .watchingProfiles(model)
    }

    // MARK: Fields

    private func edit<Value>(_ value: Binding<Value>, _ field: QuickBolusChange.Fields) -> Binding<Value> {
        Binding(
            get: { value.wrappedValue },
            set: {
                value.wrappedValue = $0
                touched.insert(field)
            })
    }

    /// Grams are held back while the segment running now is known to have no carb ratio. Profiles not read yet don't
    /// hold them back here: the save checks them again, read fresh, and sends nothing without one.
    private var carbRatioProblem: String? {
        guard enabled, increment == .grams, model.activeSegmentHasCarbRatio == false else { return nil }
        return QuickBolusCopy.refusal(.carbRatioMissing)
    }

    /// A step the pump holds outside the offered choices, left as it is by the change: TandemKit won't send it back,
    /// and both steps go with every save, so nothing can be saved until it is set to a listed one. The step shows as
    /// the pump has it rather than swapped for a listed one, which a save would then send as the user's choice.
    private var heldStepProblem: String? {
        guard let change, !change.isEmpty, let held = QuickBolus.heldStep(change) else { return nil }
        return QuickBolusCopy.refusal(.stepHeld(held))
    }

    /// What a save would send, with the mask from what the pump last reported; nil before it is read.
    private var change: QuickBolusChange? {
        guard let pump else { return nil }
        return QuickBolusChange(
            enabled: enabled, increment: increment, unitsIncrementMilliunits: unitsStep,
            carbsIncrementMilligrams: carbsStep, pump: pump)
    }

    /// A new report from the pump, read on its global settings notice or as this screen opened: the values the user
    /// hasn't touched follow it, and those they have stay as they chose. A save names each value that differs from
    /// this report, so an untouched one never sends back what the pump had before. While a save is out, the save's
    /// own read decides what shows once it ends.
    private func pumpReported() {
        guard !working else { return }
        if !touched.isEmpty { note = QuickBolusCopy.changedOnPump }
        followPump(keeping: touched)
    }

    /// The fields go back to the pump's settings, apart from those in `keeping`: the settings read after a save where
    /// it brought them, which the app's mirrored copy can lag, otherwise the last reported.
    private func followPump(_ reported: QuickBolusSettings? = nil, keeping: QuickBolusChange.Fields = []) {
        guard let pump = reported ?? pump else { return }
        if !keeping.contains(.enabled) { enabled = pump.enabled }
        if !keeping.contains(.increment) { increment = pump.increment }
        if !keeping.contains(.unitsStep) { unitsStep = pump.unitsIncrementMilliunits }
        if !keeping.contains(.carbsStep) { carbsStep = pump.carbsIncrementMilligrams }
    }

    // MARK: Saving

    private func save() {
        guard let change, !change.isEmpty else { return }
        working = true
        note = nil
        Task {
            let sentAt = model.now
            let result = await model.saveQuickBolus(change)
            note = result.message
            working = false
            // Once the write reached the pump, whatever it answered, the screen goes back to what the pump reports,
            // read after the write, so a value it didn't take isn't left looking saved. A save stopped before
            // sending keeps the choice to correct, over whatever the pump reported while it was held: a value the user
            // hasn't touched must not go back to the pump as it was before that.
            guard result.sent else { return followPump(keeping: touched) }
            touched = []
            // Only a report from the save on counts from here; with no read after it, one is asked for.
            readSince = sentAt
            followPump(result.settings)
            if result.settings == nil { readFailed = !(await model.refreshQuickBolusSettings()) }
        }
    }
}
