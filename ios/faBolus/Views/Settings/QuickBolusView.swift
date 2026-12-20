import PhoneApp
import SwiftUI
import faBolusCore

/// The pump button's quick bolus, for a pump with no screen of its own, following Tandem's Mobi app's Quick Bolus
/// screen: the switch, and while it is on whether each press adds units or grams of carbs and how many (0.5, 1, 2 or
/// 5 U; 2, 5, 10 or 15 g). Grams need a carb ratio in the segment of the active profile running now, so every profile
/// is read while the screen is open. The settings are read as the screen opens and nothing is sent until Save; a
/// value the user hasn't touched follows what the pump reports. Dose path: these settings let the pump's button give
/// a bolus.
struct QuickBolusView: View {
    @Bindable var model: AppModel
    @State private var enabled = false
    @State private var increment = QuickBolusIncrement.units
    @State private var unitsStep = QuickBolus.unitsChoicesMilliunits[0]
    @State private var carbsStep = QuickBolus.carbsChoicesMilligrams[0]
    @State private var edited = false
    @State private var readFailed = false
    @State private var note: String?
    @State private var working = false

    /// The fields start at what the pump last reported.
    init(model: AppModel) {
        _model = Bindable(wrappedValue: model)
        if let pump = model.quickBolusSettings {
            _enabled = State(initialValue: pump.enabled)
            _increment = State(initialValue: pump.increment)
            _unitsStep = State(initialValue: pump.unitsIncrementMilliunits)
            _carbsStep = State(initialValue: pump.carbsIncrementMilligrams)
        }
    }

    var body: some View {
        Form {
            if model.quickBolusSettings == nil {
                Section {
                    Text(readFailed ? QuickBolusCopy.readFailed : QuickBolusCopy.reading)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section {
                    Toggle(QuickBolusCopy.toggle, isOn: edit($enabled))
                } footer: {
                    Text(QuickBolusCopy.offHelp)
                }
                if enabled {
                    Section {
                        Picker(QuickBolusCopy.stepType, selection: edit($increment)) {
                            ForEach(QuickBolusIncrement.allCases, id: \.self) {
                                Text(QuickBolusCopy.typeName($0)).tag($0)
                            }
                        }
                        switch increment {
                        case .units:
                            Picker(QuickBolusCopy.step, selection: edit($unitsStep)) {
                                ForEach(QuickBolus.choices(.units, holding: model.quickBolusSettings), id: \.self) {
                                    Text(QuickBolus.choiceText(.units, $0)).tag($0)
                                }
                            }
                        case .grams:
                            Picker(QuickBolusCopy.step, selection: edit($carbsStep)) {
                                ForEach(QuickBolus.choices(.grams, holding: model.quickBolusSettings), id: \.self) {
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
        .task { readFailed = !(await model.refreshQuickBolusSettings()) }
        .onChange(of: model.quickBolusSettings) { _, _ in if !edited { followPump() } }
        .watchingProfiles(model)
    }

    // MARK: Fields

    private func edit<Value>(_ value: Binding<Value>) -> Binding<Value> {
        Binding(
            get: { value.wrappedValue },
            set: {
                value.wrappedValue = $0
                edited = true
            })
    }

    /// Grams are held back while the segment running now is known to have no carb ratio, as Tandem's Mobi app holds
    /// them. Profiles not read yet don't hold them back here: the save checks them again, read fresh, and sends
    /// nothing without one.
    private var carbRatioProblem: String? {
        guard enabled, increment == .grams, model.activeSegmentHasCarbRatio == false else { return nil }
        return QuickBolusCopy.refusal(.carbRatioMissing)
    }

    /// A step the pump holds outside Tandem's choices, left as it is by the change: TandemKit won't send it back,
    /// and both steps go with every save, so nothing can be saved until it is set to a listed one. The step shows as
    /// the pump has it rather than swapped for a listed one, which a save would then send as the user's choice.
    private var heldStepProblem: String? {
        guard let change, !change.isEmpty, let held = QuickBolus.heldStep(change) else { return nil }
        return QuickBolusCopy.refusal(.stepHeld(held))
    }

    /// What a save would send, with the mask from what the pump last reported; nil before it is read.
    private var change: QuickBolusChange? {
        guard let pump = model.quickBolusSettings else { return nil }
        return QuickBolusChange(
            enabled: enabled, increment: increment, unitsIncrementMilliunits: unitsStep,
            carbsIncrementMilligrams: carbsStep, pump: pump)
    }

    /// The fields go back to the pump's settings: those read after a save where it brought them, which the app's
    /// mirrored copy can lag, otherwise the last reported.
    private func followPump(_ reported: QuickBolusSettings? = nil) {
        guard let pump = reported ?? model.quickBolusSettings else { return }
        enabled = pump.enabled
        increment = pump.increment
        unitsStep = pump.unitsIncrementMilliunits
        carbsStep = pump.carbsIncrementMilligrams
    }

    // MARK: Saving

    private func save() {
        guard let change, !change.isEmpty else { return }
        working = true
        note = nil
        Task {
            let result = await model.saveQuickBolus(change)
            note = result.message
            working = false
            // Once the write reached the pump, whatever it answered, the screen goes back to what the pump reports,
            // read after the write, so a value it didn't take isn't left looking saved. A save stopped before
            // sending keeps the choice to correct.
            guard result.sent else { return }
            edited = false
            followPump(result.settings)
        }
    }
}
