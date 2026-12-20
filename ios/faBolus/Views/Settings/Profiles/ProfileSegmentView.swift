import PhoneApp
import SwiftUI
import faBolusCore

/// One time segment, following Tandem's Mobi app's segment screen: its start, basal rate, carb ratio, correction
/// factor and target, checked in the app's order before one write saves it. A new profile's first segment starts
/// at midnight and creates the profile. Glucose values show in the user's unit; what is sent is the pump's.
struct ProfileSegmentView: View {
    @Bindable var model: AppModel
    private let profileID: Int?
    private let index: Int?
    private var draft: Binding<ProfileDraft?>?
    private let onSaved: (PersonalProfile?, String) -> Void

    @State private var startMinute = 0
    @State private var basal = ""
    @State private var carbRatio = ""
    @State private var correctionFactor = ""
    @State private var target: Int?
    @State private var loaded = false
    @State private var note: String?
    @State private var questions: [PersonalProfiles.SegmentQuestion] = []
    @State private var pendingValues: ProfileSegmentValues?
    @State private var confirmingDelete = false
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    /// A segment of a profile on the pump: `index` is the pump's, nil for a new one.
    init(model: AppModel, profileID: Int, index: Int?, onSaved: @escaping (String) -> Void) {
        self.model = model
        self.profileID = profileID
        self.index = index
        self.onSaved = { _, words in onSaved(words) }
    }

    /// A new profile's first segment, which creates it.
    init(model: AppModel, draft: Binding<ProfileDraft?>, onCreated: @escaping (PersonalProfile?, String) -> Void) {
        self.model = model
        profileID = nil
        index = nil
        self.draft = draft
        onSaved = onCreated
    }

    private var profile: PersonalProfile? { profileID.flatMap(model.personalProfile(id:)) }
    private var original: InsulinDeliveryProfile.Segment? {
        guard let profile, let index, profile.segments.indices.contains(index) else { return nil }
        return profile.segments[index]
    }
    private var carbs: Bool { profile?.carbEntryEnabled ?? draft?.wrappedValue?.carbEntryEnabled ?? true }
    private var unit: GlucoseUnit { model.settings.glucoseUnit }
    /// The midnight segment, and a new profile's first, keep their start.
    private var startIsFixed: Bool { profile == nil || original?.startMinute == 0 }

    var body: some View {
        Form {
            Section {
                if startIsFixed {
                    LabeledContent(ProfilesCopy.start, value: profileClock(0))
                } else {
                    MinutesPicker(title: ProfilesCopy.start, minutes: $startMinute, range: 0...(24 * 60 - 1))
                }
                valueField(ProfilesCopy.basal, text: $basal, suffix: ProfilesCopy.unitsPerHour)
                if carbs { valueField(ProfilesCopy.carbRatio, text: $carbRatio, suffix: ProfilesCopy.gramsPerUnit) }
                valueField(
                    ProfilesCopy.correctionFactor, text: $correctionFactor, suffix: ProfilesCopy.perUnit(unit),
                    keyboard: .numberPad)
                targetRow
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if startIsFixed { Text(ProfilesCopy.firstAtMidnight) }
                    if model.controlIQOn { Text(ProfilesCopy.fixedTarget(unit)) }
                    if let note { Text(note) }
                }
            }
            Section {
                Button(ProfilesCopy.save) { save() }
                    .disabled(working || model.pump.link != .connected)
                if let profile, let index, PersonalProfiles.segmentDeletion(index: index, in: profile) != nil {
                    Button(ProfilesCopy.deleteSegment, role: .destructive) { confirmingDelete = true }
                        .disabled(working || model.pump.link != .connected)
                }
            }
        }
        .navigationTitle(original == nil ? ProfilesCopy.newSegment : ProfilesCopy.segment)
        .onAppear(perform: load)
        .confirmationDialog(
            questions.first.map(ProfilesCopy.question) ?? "", isPresented: asking, titleVisibility: .visible
        ) {
            Button(ProfilesCopy.saveAnyway) { answered() }
            Button(ProfilesCopy.goBack, role: .cancel) {
                questions = []
                pendingValues = nil
            }
        }
        .confirmationDialog(
            ProfilesCopy.deleteSegmentQuestion, isPresented: $confirmingDelete, titleVisibility: .visible
        ) {
            Button(ProfilesCopy.deleteSegment, role: .destructive) { deleteSegment() }
            Button("Cancel", role: .cancel) {}
        }
        .watchingProfiles(model)
    }

    // MARK: Fields

    private func valueField(
        _ title: String, text: Binding<String>, suffix: String, keyboard: UIKeyboardType = .decimalPad
    ) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(ProfilesCopy.notSet, text: text)
                    .keyboardType(keyboard).multilineTextAlignment(.trailing)
                Text(suffix).foregroundStyle(.secondary)
            }
        }
    }

    /// The target, from Tandem's mg/dL values shown in the user's unit; fixed while Control-IQ is on.
    @ViewBuilder private var targetRow: some View {
        if model.controlIQOn {
            LabeledContent(
                ProfilesCopy.target,
                value: fixedTarget.map { "\(unit.format(mgdl: $0)) \(ProfilesCopy.unitName(unit))" }
                    ?? ProfilesCopy.notSet)
        } else {
            Picker(ProfilesCopy.target, selection: $target) {
                Text(ProfilesCopy.notSet).tag(Int?.none)
                ForEach(PersonalProfiles.targetChoices, id: \.self) { mgdl in
                    Text("\(unit.format(mgdl: mgdl)) \(ProfilesCopy.unitName(unit))").tag(Int?.some(mgdl))
                }
            }
        }
    }

    /// With Control-IQ on the target isn't the user's: a new segment takes Control-IQ's, which the screen shows, and
    /// an existing one keeps what it has, unset included.
    private var fixedTarget: Int? { PersonalProfiles.controlIQTarget(keeping: original, isNew: original == nil) }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let original else {
            // A new segment starts an hour after the latest one, a time no other segment has.
            if let latest = profile?.segments.map(\.startMinute).max() { startMinute = min(latest + 60, 24 * 60 - 1) }
            return
        }
        let values = ProfileSegmentValues(original)
        startMinute = values.startMinute
        basal = values.basalMilliunits.map(PersonalProfiles.basalText) ?? ""
        carbRatio = values.carbRatioMilli.map(PersonalProfiles.carbRatioText) ?? ""
        correctionFactor = values.correctionFactor.map { unit.format(mgdl: $0) } ?? ""
        target = values.targetMgdl
    }

    // MARK: Saving

    /// The values as entered, or nil (with the reason shown) when one isn't a value the screen takes.
    private func enteredValues() -> ProfileSegmentValues? {
        func parsed<T>(_ text: String, _ parse: (String) -> T?) -> (ok: Bool, value: T?) {
            let typed = text.trimmingCharacters(in: .whitespaces)
            if typed.isEmpty { return (true, nil) }
            let value = parse(typed)
            return (value != nil, value)
        }
        let basalValue = parsed(basal, PersonalProfiles.basalMilliunits)
        // With carbs off the carb ratio isn't shown: a segment keeps the one it has.
        let kept = original.flatMap { ProfileSegmentValues($0).carbRatioMilli }
        let ratioValue = carbs ? parsed(carbRatio, PersonalProfiles.carbRatioMilli) : (ok: true, value: kept)
        let factorValue = parsed(correctionFactor) { PersonalProfiles.correctionFactor($0, unit: unit) }
        guard basalValue.ok, ratioValue.ok, factorValue.ok else {
            note = ProfilesCopy.refusal(.outOfRange)
            return nil
        }
        return ProfileSegmentValues(
            startMinute: startIsFixed ? (original?.startMinute ?? 0) : startMinute, basalMilliunits: basalValue.value,
            carbRatioMilli: ratioValue.value, targetMgdl: model.controlIQOn ? fixedTarget : target,
            correctionFactor: factorValue.value)
    }

    private func save() {
        note = nil
        // The segment opened is gone from the pump's read: nothing is saved over another one.
        if index != nil, original == nil {
            note = ProfilesCopy.segmentGone
            return
        }
        guard let values = enteredValues() else { return }
        let check = PersonalProfiles.check(
            values, index: original == nil ? nil : index, in: profile, carbEntry: carbs,
            basalLimitMilliunits: model.basalLimitMilliunits)
        switch check {
        case .refused(let refusal): note = ProfilesCopy.refusal(refusal)
        case .ask(let asked) where asked.isEmpty: send(values)
        case .ask(let asked):
            pendingValues = values
            questions = asked
        }
    }

    private var asking: Binding<Bool> {
        Binding(get: { !questions.isEmpty }, set: { if !$0 { questions = [] } })
    }

    /// One question answered with Save: the next is asked, or the segment is saved.
    private func answered() {
        questions.removeFirst()
        if questions.isEmpty, let values = pendingValues {
            pendingValues = nil
            send(values)
        }
    }

    private func send(_ values: ProfileSegmentValues) {
        guard
            let write = PersonalProfiles.segmentWrite(
                values, index: original == nil ? nil : index, in: profile, draft: draft?.wrappedValue)
        else { return }
        submit(write)
    }

    private func deleteSegment() {
        guard let profile, let index, let write = PersonalProfiles.segmentDeletion(index: index, in: profile) else {
            return
        }
        submit(write)
    }

    private func submit(_ write: ProfileWrite) {
        working = true
        Task {
            let result = await model.saveProfile(write)
            working = false
            if result.succeeded {
                onSaved(result.profile, result.message)
                dismiss()
            } else {
                note = result.message
            }
        }
    }
}
