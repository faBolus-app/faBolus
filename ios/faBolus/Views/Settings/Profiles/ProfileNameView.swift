import PhoneApp
import SwiftUI
import faBolusCore

/// Naming a profile: a new profile (Next opens its draft), a rename, or a copy's name (Save sends the write). Names
/// keep to the allowed characters, and no two are the same.
struct ProfileNameView: View {
    enum Mode {
        case new
        case rename(PersonalProfile)
        case copy(PersonalProfile)
    }

    @Bindable var model: AppModel
    let mode: Mode
    var onSaved: (String) -> Void = { _ in }

    @State private var name = ""
    @State private var loaded = false
    @State private var note: String?
    @State private var working = false
    /// The pump may have made the change, though its answer went missing: a second try could make it twice.
    @State private var unconfirmed = false
    @State private var openingDraft = false
    @Environment(\.dismiss) private var dismiss

    private var original: String? {
        if case .rename(let profile) = mode { return profile.name }
        return nil
    }

    private var problem: PersonalProfiles.NameProblem? {
        PersonalProfiles.nameProblem(
            name, original: original, existing: (model.personalProfiles ?? []).map(\.name))
    }

    var body: some View {
        Form {
            Section {
                TextField(ProfilesCopy.name, text: $name)
                    .textInputAutocapitalization(.words).autocorrectionDisabled()
                    // Whatever the pump's name field can't take is dropped as it is typed.
                    .onChange(of: name) { _, typed in
                        let kept = PersonalProfiles.filteredName(typed)
                        if kept != typed { name = kept }
                    }
            } footer: {
                Text(problem.flatMap(ProfilesCopy.nameProblem) ?? ProfilesCopy.nameHint)
            }
            Section {
                Button(isNew ? ProfilesCopy.next : ProfilesCopy.save) { go() }
                    .disabled(working || unconfirmed || problem != nil || (!isNew && model.pump.link != .connected))
            }
            if let note {
                Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(title)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let original { name = original }
        }
        .navigationDestination(isPresented: $openingDraft) {
            ProfileDetailView(
                model: model,
                draft: ProfileDraft(name: name, active: model.personalProfiles?.first(where: \.isActive)))
        }
        .watchingProfiles(model)
    }

    private var isNew: Bool {
        if case .new = mode { return true }
        return false
    }

    private var title: String {
        switch mode {
        case .new: return ProfilesCopy.newProfile
        case .rename: return ProfilesCopy.renameTitle
        case .copy: return ProfilesCopy.copyTitle
        }
    }

    private func go() {
        let saved = PersonalProfiles.savedName(name)
        let write: ProfileWrite
        switch mode {
        case .new:
            // Nothing goes to the pump yet: the first segment creates the profile.
            openingDraft = true
            return
        case .rename(let profile): write = .rename(profileID: profile.profileID, slot: profile.slot, name: saved)
        case .copy(let profile): write = .duplicate(sourceID: profile.profileID, name: saved)
        }
        working = true
        note = nil
        Task {
            let result = await model.saveProfile(write)
            working = false
            if result.succeeded {
                onSaved(result.message)
                dismiss()
            } else {
                note = result.message
                unconfirmed = result.unconfirmed
            }
        }
    }
}
