import PhoneApp
import SwiftUI
import faBolusCore

/// One time segment: its start, basal rate, carb ratio, correction factor and target, checked in order before one
/// write saves it. A new profile's first segment starts at midnight and creates the profile. Glucose values show in
/// the user's unit; what is sent is the pump's.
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
    /// `entered` as the screen opened.
    @State private var openedAs: [String] = []
    @State private var note: String?
    /// What the user has still to answer before the segment is saved, the first one asked now.
    @State private var questions: [PersonalProfiles.SegmentQuestion] = []
    @State private var asking = false
    /// The dialog closing was answered with Save, rather than left.
    @State private var savesAnyway = false
    @State private var pendingValues: ProfileSegmentValues?
    @State private var confirmingDelete = false
    @State private var working = false
    /// The segment as the screen opened it. Each save and delete finds it again by its start and values: the
    /// pump's index moves when a segment is added, deleted or moved, so after an answer that went missing the
    /// index alone could name another segment.
    @State private var opened: InsulinDeliveryProfile.Segment?
    /// A write's answer went missing. The read after it shows what the pump has, and this screen offers nothing
    /// more, so a second tap can't repeat a change the pump may have made.
    @State private var unsure = false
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
    private var editing: Bool { index != nil }
    /// The segment at the index the screen was opened with, before it is loaded.
    private var atIndex: InsulinDeliveryProfile.Segment? {
        guard let profile, let index, profile.segments.indices.contains(index) else { return nil }
        return profile.segments[index]
    }
    /// The opened segment in the pump's latest read, with the index the pump knows it by now; nil once it is
    /// gone or changed. Before the screen has loaded it, the one at the index it was opened with.
    private var current: (index: Int, segment: InsulinDeliveryProfile.Segment)? {
        guard loaded else { return index.flatMap { i in atIndex.map { (i, $0) } } }
        guard let profile, let opened, let i = profile.segments.firstIndex(of: opened) else { return nil }
        return (i, profile.segments[i])
    }
    private var original: InsulinDeliveryProfile.Segment? { current?.segment }
    private var gone: Bool { editing && loaded && current == nil }
    private var carbs: Bool { profile?.carbEntryEnabled ?? draft?.wrappedValue?.carbEntryEnabled ?? true }
    private var unit: GlucoseUnit { model.settings.glucoseUnit }
    /// The midnight segment, and a new profile's first, keep their start.
    private var startIsFixed: Bool { profile == nil || (opened ?? atIndex)?.startMinute == 0 }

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
                    if gone, note == nil { Text(ProfilesCopy.segmentGone) }
                    if let note { Text(note) }
                }
            }
            Section {
                Button(ProfilesCopy.save) { save() }
                    .disabled(working || unsure || gone || model.pump.link != .connected)
                if let profile, let current,
                    PersonalProfiles.segmentDeletion(index: current.index, in: profile) != nil
                {
                    Button(ProfilesCopy.deleteSegment, role: .destructive) { confirmingDelete = true }
                        .disabled(working || unsure || model.pump.link != .connected)
                }
            }
        }
        .navigationTitle(editing ? ProfilesCopy.segment : ProfilesCopy.newSegment)
        .asksBeforeLeaving(unsaved: loaded && !working && !unsure && !gone && entered != openedAs)
        .onAppear(perform: load)
        .alert(
            questions.first.map(ProfilesCopy.question) ?? "", isPresented: $asking
        ) {
            Button(ProfilesCopy.saveAnyway) { savesAnyway = true }
            Button(ProfilesCopy.goBack, role: .cancel) {}
        }
        .onChange(of: asking) { _, isAsking in if !isAsking { questionClosed() } }
        .alert(
            ProfilesCopy.deleteSegmentQuestion(profileClock(opened?.startMinute ?? 0)),
            isPresented: $confirmingDelete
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

    /// The target, from the offered mg/dL values shown in the user's unit; fixed while Control-IQ is on.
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
    private var fixedTarget: Int? { PersonalProfiles.controlIQTarget(keeping: original, isNew: !editing) }

    /// The fields as typed, to tell whether the user changed any since the screen opened.
    private var entered: [String] {
        ["\(startMinute)", basal, carbRatio, correctionFactor, target.map(String.init) ?? ""]
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        defer { openedAs = entered }
        opened = atIndex
        guard let original = opened else {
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
        // The segment opened is gone from the pump's read, or changed: nothing is saved over another one.
        if editing, current == nil {
            note = ProfilesCopy.segmentGone
            return
        }
        guard let values = enteredValues() else { return }
        let check = PersonalProfiles.check(
            values, index: current?.index, in: profile, carbEntry: carbs,
            basalLimitMilliunits: model.basalLimitMilliunits)
        switch check {
        case .refused(let refusal): note = ProfilesCopy.refusal(refusal)
        case .ask(let asked) where asked.isEmpty: send(values)
        case .ask(let asked):
            pendingValues = values
            questions = asked
            asking = true
        }
    }

    /// A question's dialog closed. Answered with Save, the next question is asked, or with none left the segment is
    /// saved; left any other way, nothing is. Only once it has closed: SwiftUI closes a dialog after its button's
    /// action, so a next question asked from the button closed with the first, and nothing was saved.
    private func questionClosed() {
        guard savesAnyway, !questions.isEmpty else {
            questions = []
            pendingValues = nil
            return
        }
        savesAnyway = false
        questions.removeFirst()
        if !questions.isEmpty {
            asking = true
        } else if let values = pendingValues {
            pendingValues = nil
            send(values)
        }
    }

    private func send(_ values: ProfileSegmentValues) {
        guard
            !(editing && current == nil),
            let write = PersonalProfiles.segmentWrite(
                values, index: current?.index, in: profile, draft: draft?.wrappedValue)
        else { return }
        submit(write)
    }

    private func deleteSegment() {
        guard let profile, let current,
            let write = PersonalProfiles.segmentDeletion(index: current.index, in: profile)
        else {
            note = ProfilesCopy.segmentGone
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
                if result.unconfirmed { unsure = true }
                note = result.message
            }
        }
    }
}
