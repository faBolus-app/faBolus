import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's own settings on a screen of their own: the same rows the Pump screen shows in its "Pump settings"
/// group, for a caller with no app model, where every row is read-only.
struct PumpSettingsReadOnlyView: View {
    let display: PumpDisplay
    /// The app, for the screens a row opens; nil shows every row read-only.
    var model: AppModel?

    var body: some View {
        Form {
            PumpSettingsSection(display: display, model: model)
        }
        .navigationTitle("Pump settings")
        .task {
            if let model, model.offersQuickBolus { await model.refreshQuickBolusSettings() }
        }
    }
}

/// The pump's own settings, read from it and shown as they are, in the order Tandem's Mobi app lists them under
/// Settings › Pump. For a pump with no screen, the phone is the only place to see them. A row opens an editor only
/// when the pump offers one; otherwise it shows the value read-only. Nothing here changes the pump by itself.
/// The quick bolus row's value needs `AppModel.refreshQuickBolusSettings()` as the containing screen opens.
struct PumpSettingsSection: View {
    let display: PumpDisplay
    var model: AppModel?
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        Section {
            profilesRow
            if let model, model.offersControlIQSettings {
                NavigationLink {
                    ControlIQSettingsView(model: model)
                } label: {
                    LabeledContent("Control-IQ", value: controlIQState(model))
                }
            }
            if let model, model.offersQuickBolus {
                NavigationLink {
                    QuickBolusView(model: model)
                } label: {
                    LabeledContent(
                        "Quick bolus",
                        value: model.quickBolusSettings.map(QuickBolusCopy.summary) ?? PumpDisplay.unknown)
                }
            }
            if let model, model.offersDeliveryLimits {
                NavigationLink {
                    DeliveryLimitsView(model: model)
                } label: {
                    limitsLabel
                }
            } else {
                limitsLabel
            }
            if let model, model.offersSleepSchedules {
                NavigationLink {
                    SleepSchedulesView(model: model)
                } label: {
                    LabeledContent("Sleep schedules", value: model.sleepSchedulesSummary)
                }
            } else {
                LabeledContent("Sleep schedules", value: display.sleepSchedule ?? PumpDisplay.unknown)
            }
            LabeledContent("Pump time & date", value: display.pumpClock(in: timeZone) ?? PumpDisplay.unknown)
            if let model, model.offersPumpInfo {
                NavigationLink("Pump info") { PumpInfoView(model: model) }
            }
        } header: {
            Text("Pump settings")
        } footer: {
            Text(footer)
        }
    }

    /// The personal profiles' editor where the pump offers one, which shows the active profile itself; otherwise
    /// the active profile, read-only, on a screen of its own.
    @ViewBuilder private var profilesRow: some View {
        if let model, model.offersProfiles {
            NavigationLink {
                ProfilesView(model: model)
            } label: {
                LabeledContent("Personal profiles", value: activeProfileName)
            }
        } else {
            NavigationLink {
                ActiveProfileView(display: display)
            } label: {
                LabeledContent("Personal profiles", value: activeProfileName)
            }
        }
    }

    private var limitsLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Delivery limits")
            Text(
                "Max bolus \(display.maxBolusSetting ?? PumpDisplay.unknown) · Basal limit "
                    + (display.maxBasal ?? PumpDisplay.unknown)
            )
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Names exactly the settings that change from the phone, as the pump offers their editors.
    private var footer: String {
        let editable: [String] =
            model.map { model in
                [
                    (model.offersProfiles, "personal profiles"),
                    (model.offersControlIQSettings, "Control-IQ"),
                    (model.offersQuickBolus, "quick bolus"),
                    (model.offersDeliveryLimits, "delivery limits"),
                    (model.offersSleepSchedules, "sleep schedules")
                ]
                .filter(\.0).map(\.1)
            } ?? []
        guard let last = editable.last else { return "As the pump last reported them. faBolus doesn't change them." }
        let names = editable.count == 1 ? last : editable.dropLast().joined(separator: ", ") + " and " + last
        let sentence = (editable.count < 5 ? "only " : "") + names + " can be changed here."
        return "As the pump last reported them. " + sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    /// On or off as the pump last reported Control-IQ's settings.
    private func controlIQState(_ model: AppModel) -> String {
        guard let settings = model.controlIQSettings else { return PumpDisplay.unknown }
        return settings.enabled ? ControlIQSettingsCopy.on : ControlIQSettingsCopy.off
    }

    private var activeProfileName: String {
        guard let profile = display.pump.profile?.value else { return PumpDisplay.unknown }
        return profile.name.isEmpty ? "—" : profile.name
    }
}

/// The active profile as the pump last reported it, read-only, for a pump whose profiles aren't edited from the
/// phone.
private struct ActiveProfileView: View {
    let display: PumpDisplay

    var body: some View {
        Form {
            Section {
                ForEach(profileRows, id: \.0) { row in LabeledContent(row.0, value: row.1) }
                if let profile {
                    ForEach(Array(profile.segments.enumerated()), id: \.offset) { _, segment in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(time(segment.startMinute)).font(.subheadline.weight(.semibold))
                            Text(segmentText(segment, carbEntry: profile.carbEntryEnabled)).font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                if profile == nil { Text("Read from the pump once it connects.") }
            }
        }
        .navigationTitle("Active profile")
    }

    private var profile: InsulinDeliveryProfile? { display.pump.profile?.value }

    private var profileRows: [(String, String)] {
        guard let profile else { return [] }
        return [
            ("Name", profile.name.isEmpty ? "—" : profile.name),
            ("Insulin duration", "\(profile.insulinDurationMinutes / 60) h \(profile.insulinDurationMinutes % 60) m"),
            ("Carbs", profile.carbEntryEnabled ? "On" : "Off")
        ]
    }

    private func time(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    private func segmentText(_ s: InsulinDeliveryProfile.Segment, carbEntry: Bool) -> String {
        var parts: [String] = []
        if let basal = s.basalUnitsPerHour { parts.append(String(format: "Basal %.2f U/hr", basal)) }
        if carbEntry, let ratio = s.carbRatio { parts.append(String(format: "1 U : %.0f g", ratio)) }
        if let isf = s.insulinSensitivity { parts.append("ISF \(display.unit.format(mgdl: isf))") }
        if let target = s.targetMgdl { parts.append("Target \(display.unit.format(mgdl: target))") }
        return parts.joined(separator: " · ")
    }
}
