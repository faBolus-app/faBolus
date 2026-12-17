import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's personal profiles, for a pump with no screen of its own, following Tandem's Mobi app's Personal
/// Profiles list: every profile, the active one marked, and a new one while there is room. Every slot is read
/// while these screens are open; what shows is what the pump last reported.
struct ProfilesView: View {
    @Bindable var model: AppModel
    @State private var retrying = false

    var body: some View {
        Form {
            if let profiles = model.personalProfiles {
                Section {
                    if profiles.isEmpty { Text(ProfilesCopy.none).foregroundStyle(.secondary) }
                    ForEach(profiles) { profile in
                        NavigationLink {
                            ProfileDetailView(model: model, profileID: profile.profileID)
                        } label: {
                            LabeledContent(profile.name, value: profile.isActive ? ProfilesCopy.active : "")
                        }
                    }
                }
                Section {
                    NavigationLink {
                        ProfileNameView(model: model, mode: .new)
                    } label: {
                        Label(ProfilesCopy.newProfile, systemImage: "plus.circle")
                    }
                    .disabled(!PersonalProfiles.canAddProfile(count: profiles.count) || model.pump.link != .connected)
                } footer: {
                    if !PersonalProfiles.canAddProfile(count: profiles.count) { Text(ProfilesCopy.full) }
                }
            } else {
                Section {
                    Text(retrying ? ProfilesCopy.reading : ProfilesCopy.notRead).foregroundStyle(.secondary)
                    Button("Try again") { retry() }
                        .disabled(retrying || model.pump.link != .connected)
                }
            }
        }
        .navigationTitle(ProfilesCopy.title)
        .watchingProfiles(model)
    }

    private func retry() {
        retrying = true
        Task {
            await model.refreshProfiles()
            retrying = false
        }
    }
}

/// While any profiles screen is open the pump's slots are read, and again on each profile notice; once the last
/// one closes, no more. Counted across the screens, so moving between them doesn't read every slot again.
@MainActor
private enum ProfilesWatching {
    static var open = 0
    static var watching = false
}

private struct WatchesProfiles: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content
            .onAppear {
                ProfilesWatching.open += 1
                guard !ProfilesWatching.watching else { return }
                ProfilesWatching.watching = true
                Task { await model.watchProfiles(true) }
            }
            .onDisappear {
                ProfilesWatching.open -= 1
                // A moment's grace: pushing the next screen can close this one before the next one opens.
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    guard ProfilesWatching.open == 0, ProfilesWatching.watching else { return }
                    ProfilesWatching.watching = false
                    await model.watchProfiles(false)
                }
            }
    }
}

extension View {
    func watchingProfiles(_ model: AppModel) -> some View { modifier(WatchesProfiles(model: model)) }
}

/// A time by the pump's clock, which has no time zone.
func profileClock(_ minute: Int) -> String {
    let utc = TimeZone(identifier: "UTC") ?? .gmt
    return Date(timeIntervalSince1970: TimeInterval((minute % 1440) * 60)).formatted(
        Date.FormatStyle(date: .omitted, time: .shortened, timeZone: utc))
}

/// Hours and minutes in a range of minutes, as Tandem's Mobi app's wheels offer them.
struct MinutesPicker: View {
    let title: String
    @Binding var minutes: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Picker("Hours", selection: hours) {
                ForEach((range.lowerBound / 60)...(range.upperBound / 60), id: \.self) { Text("\($0) h").tag($0) }
            }
            .labelsHidden()
            Picker("Minutes", selection: mins) {
                ForEach(0..<60, id: \.self) { Text("\($0) min").tag($0) }
            }
            .labelsHidden()
        }
    }

    private var hours: Binding<Int> {
        Binding(get: { minutes / 60 }, set: { minutes = clamp($0 * 60 + minutes % 60) })
    }

    private var mins: Binding<Int> {
        Binding(get: { minutes % 60 }, set: { minutes = clamp((minutes / 60) * 60 + $0) })
    }

    private func clamp(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }
}
