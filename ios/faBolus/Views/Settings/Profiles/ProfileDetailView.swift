import PhoneApp
import SwiftUI
import faBolusCore

/// One personal profile: its time segments and basal per day, its bolus settings, and the options (make active,
/// rename, copy, delete). A new profile is a draft here until its first segment is saved, which creates it on the
/// pump.
struct ProfileDetailView: View {
    @Bindable var model: AppModel
    @State private var profileID: Int?
    @State private var draft: ProfileDraft?
    @State private var message: String?
    @State private var working = false
    @State private var confirming: Question?
    @State private var renaming = false
    @State private var copying = false
    @Environment(\.dismiss) private var dismiss

    private enum Question: Identifiable {
        case activate, copy, delete
        var id: Self { self }
    }

    init(model: AppModel, profileID: Int) {
        self.model = model
        _profileID = State(initialValue: profileID)
    }

    init(model: AppModel, draft: ProfileDraft) {
        self.model = model
        _draft = State(initialValue: draft)
    }

    private var profile: PersonalProfile? { profileID.flatMap(model.personalProfile(id:)) }
    private var unit: GlucoseUnit { model.settings.glucoseUnit }
    private var connected: Bool { model.pump.link == .connected }

    var body: some View {
        Form {
            if let profile {
                segmentsSection(profile)
                bolusSection(profile)
                if model.controlIQOn, !profile.isActive, !profile.isComplete {
                    Section { Text(ProfilesCopy.incompleteForControlIQ).font(.footnote).foregroundStyle(.secondary) }
                }
            } else if draft != nil {
                draftSections
            } else {
                // Gone only when a whole list is in and lacks it; with the list dropped, or not read yet, it isn't
                // known to be.
                Section {
                    Text(model.personalProfiles == nil ? ProfilesCopy.notRead : ProfilesCopy.deleted)
                        .foregroundStyle(.secondary)
                }
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(profile?.name ?? draft.map { PersonalProfiles.savedName($0.name) } ?? ProfilesCopy.title)
        .toolbar {
            if let profile {
                ToolbarItem(placement: .primaryAction) { optionsMenu(profile) }
            }
        }
        .confirmationDialog(
            questionTitle, isPresented: isConfirming, titleVisibility: .visible, presenting: confirming
        ) { question in
            switch question {
            case .activate: Button(ProfilesCopy.makeActive) { activate() }
            case .copy: Button(ProfilesCopy.copy) { copying = true }
            case .delete: Button(ProfilesCopy.delete, role: .destructive) { delete() }
            }
            Button("Cancel", role: .cancel) {}
        }
        .navigationDestination(isPresented: $renaming) {
            if let profile { ProfileNameView(model: model, mode: .rename(profile)) { message = $0 } }
        }
        .navigationDestination(isPresented: $copying) {
            if let profile { ProfileNameView(model: model, mode: .copy(profile)) { message = $0 } }
        }
        .watchingProfiles(model)
    }

    // MARK: Sections

    private func segmentsSection(_ profile: PersonalProfile) -> some View {
        Section {
            ForEach(profile.segmentsByStart) { entry in
                NavigationLink {
                    ProfileSegmentView(model: model, profileID: profile.profileID, index: entry.index) {
                        message = $0
                    }
                } label: {
                    segmentRow(entry.segment, carbs: profile.carbEntryEnabled)
                }
            }
            NavigationLink {
                ProfileSegmentView(model: model, profileID: profile.profileID, index: nil) { message = $0 }
            } label: {
                Label(ProfilesCopy.addSegment, systemImage: "plus.circle")
            }
            .disabled(!PersonalProfiles.canAddSegment(to: profile) || !connected)
            LabeledContent(
                ProfilesCopy.dailyBasal,
                value: profile.totalDailyBasalUnits.map { formatUnits($0) } ?? ProfilesCopy.notSet)
        } header: {
            Text(ProfilesCopy.segments)
        }
    }

    private func bolusSection(_ profile: PersonalProfile) -> some View {
        Section {
            NavigationLink {
                ProfileBolusSettingsView(model: model, profileID: profile.profileID) { message = $0 }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ProfilesCopy.bolusSettings)
                    Text(bolusSummary(minutes: profile.insulinDurationMinutes, carbs: profile.carbEntryEnabled))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var draftSections: some View {
        Section {
            Text(ProfilesCopy.noSegments).foregroundStyle(.secondary)
            NavigationLink {
                ProfileSegmentView(model: model, draft: $draft) { created, words in
                    message = words
                    if let created {
                        profileID = created.profileID
                        draft = nil
                    }
                }
            } label: {
                Label(ProfilesCopy.addSegment, systemImage: "plus.circle")
            }
            .disabled(!connected)
        } header: {
            Text(ProfilesCopy.segments)
        }
        if let draft {
            Section {
                NavigationLink {
                    ProfileBolusSettingsView(model: model, draft: $draft)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ProfilesCopy.bolusSettings)
                        Text(bolusSummary(minutes: draft.insulinDurationMinutes, carbs: draft.carbEntryEnabled))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func segmentRow(_ segment: InsulinDeliveryProfile.Segment, carbs: Bool) -> some View {
        var parts: [String] = []
        let basal = segment.basalUnitsPerHour.map { "\(PersonalProfiles.basalText(Int(($0 * 1000).rounded()))) U/hr" }
        parts.append(basal ?? ProfilesCopy.notSet)
        if carbs, let ratio = segment.carbRatio {
            parts.append("1 U : \(PersonalProfiles.carbRatioText(UInt32((ratio * 1000).rounded()))) g")
        }
        if let isf = segment.insulinSensitivity {
            parts.append("1 U : \(unit.format(mgdl: isf)) \(ProfilesCopy.unitName(unit))")
        }
        if let target = segment.targetMgdl { parts.append("\(ProfilesCopy.target) \(unit.format(mgdl: target))") }
        return VStack(alignment: .leading, spacing: 2) {
            Text(profileClock(segment.startMinute)).font(.subheadline.weight(.semibold))
            Text(parts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func bolusSummary(minutes: Int, carbs: Bool) -> String {
        "\(ProfilesCopy.insulinDuration) \(formatDuration(TimeInterval(minutes * 60))) · "
            + "\(ProfilesCopy.carbs) \(carbs ? "on" : "off")"
    }

    // MARK: Options

    private func optionsMenu(_ profile: PersonalProfile) -> some View {
        Menu(ProfilesCopy.options) {
            Button(ProfilesCopy.makeActive) { confirming = .activate }
                .disabled(!PersonalProfiles.canActivate(profile, controlIQOn: model.controlIQOn))
            Button(ProfilesCopy.rename) { renaming = true }
            Button(ProfilesCopy.copy) { confirming = .copy }
                .disabled(!PersonalProfiles.canAddProfile(count: model.personalProfiles?.count ?? 0))
            Button(ProfilesCopy.delete, role: .destructive) { confirming = .delete }
                .disabled(!PersonalProfiles.canDelete(profile))
        }
        .disabled(working || !connected)
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
    }

    private var questionTitle: String {
        let name = profile?.name ?? ""
        switch confirming {
        case .activate: return ProfilesCopy.activateQuestion(name)
        case .copy: return ProfilesCopy.copyQuestion(name)
        case .delete: return ProfilesCopy.deleteQuestion(name)
        case nil: return ""
        }
    }

    private func activate() {
        guard let profile else { return }
        send(.activate(profileID: profile.profileID, slot: profile.slot))
    }

    private func delete() {
        guard let profile else { return }
        send(.delete(profileID: profile.profileID, slot: profile.slot)) { if $0 { dismiss() } }
    }

    private func send(_ write: ProfileWrite, then: @escaping (Bool) -> Void = { _ in }) {
        working = true
        message = nil
        Task {
            let result = await model.saveProfile(write)
            message = result.message
            working = false
            then(result.succeeded)
        }
    }
}
