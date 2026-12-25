import PhoneApp
import SwiftUI
import faBolusCore

/// A profile's bolus settings: the insulin duration (2 to 8 hours) and carbs on or off; the max bolus is the pump's
/// delivery limit, not the profile's. While Control-IQ is on both are fixed and nothing is saved. A draft's settings
/// stay on the phone until its first segment creates the profile.
struct ProfileBolusSettingsView: View {
    @Bindable var model: AppModel
    private let profileID: Int?
    private var draft: Binding<ProfileDraft?>?
    private let onSaved: (String) -> Void

    @State private var minutes = PersonalProfiles.defaultInsulinDurationMinutes
    @State private var carbs = true
    @State private var loaded = false
    @State private var note: String?
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, profileID: Int, onSaved: @escaping (String) -> Void) {
        self.model = model
        self.profileID = profileID
        self.onSaved = onSaved
    }

    init(model: AppModel, draft: Binding<ProfileDraft?>) {
        self.model = model
        profileID = nil
        self.draft = draft
        onSaved = { _ in }
    }

    private var profile: PersonalProfile? { profileID.flatMap(model.personalProfile(id:)) }

    private var refusal: PersonalProfiles.BolusSettingsRefusal? {
        PersonalProfiles.checkBolusSettings(
            insulinDurationMinutes: minutes, carbEntry: carbs, profile: profile, controlIQOn: model.controlIQOn)
    }

    var body: some View {
        Form {
            Section {
                if model.controlIQOn {
                    LabeledContent(
                        ProfilesCopy.insulinDuration,
                        value: formatDuration(TimeInterval(PersonalProfiles.controlIQInsulinDurationMinutes * 60)))
                    LabeledContent(ProfilesCopy.carbs, value: "On")
                } else {
                    MinutesPicker(
                        title: ProfilesCopy.insulinDuration, minutes: $minutes,
                        range: PersonalProfiles.insulinDurationRange)
                    Toggle(ProfilesCopy.carbs, isOn: $carbs)
                }
            } footer: {
                if let words = refusal.flatMap(ProfilesCopy.bolusRefusal) { Text(words) }
            }
            if !model.controlIQOn {
                Section {
                    Button(ProfilesCopy.save) { save() }
                        .disabled(working || refusal != nil || (draft == nil && model.pump.link != .connected))
                }
            }
            if let note {
                Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(ProfilesCopy.bolusSettings)
        .asksBeforeLeaving(unsaved: changed)
        .onAppear(perform: load)
        .watchingProfiles(model)
    }

    /// Something differs from what the profile, or the draft, has.
    private var changed: Bool {
        guard loaded, !working, !model.controlIQOn else { return false }
        if let profile { return minutes != profile.insulinDurationMinutes || carbs != profile.carbEntryEnabled }
        guard let value = draft?.wrappedValue else { return false }
        return minutes != value.insulinDurationMinutes || carbs != value.carbEntryEnabled
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let profile {
            minutes = profile.insulinDurationMinutes
            carbs = profile.carbEntryEnabled
        } else if let value = draft?.wrappedValue {
            minutes = value.insulinDurationMinutes
            carbs = value.carbEntryEnabled
        }
    }

    private func save() {
        if let draft {
            draft.wrappedValue?.insulinDurationMinutes = minutes
            draft.wrappedValue?.carbEntryEnabled = carbs
            dismiss()
            return
        }
        guard let profile else { return }
        working = true
        note = nil
        let write = PersonalProfiles.bolusSettingsWrite(
            insulinDurationMinutes: minutes, carbEntry: carbs, profile: profile)
        Task {
            let result = await model.saveProfile(write)
            working = false
            if result.succeeded {
                onSaved(result.message)
                dismiss()
            } else {
                note = result.message
            }
        }
    }
}
