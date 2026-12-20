import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's own settings, read from it and shown as they are: for a pump with no screen, the phone is the
/// only place to see them. Nothing here changes the pump, apart from the screens a pump that offers them opens
/// from their rows: the personal profiles, Control-IQ, quick bolus, the limits, the alerts, reminders and sounds and
/// the sleep schedules, and the pump information read from it.
struct PumpSettingsReadOnlyView: View {
    let display: PumpDisplay
    /// The app, for the screens a row opens; nil shows every row read-only.
    var model: AppModel?
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        Form {
            if let model, model.offersProfiles {
                // A pump whose profiles are edited from the phone keeps them here, as Tandem's Mobi app keeps them
                // with the pump's settings; the profiles screens show the active one, so it isn't shown twice.
                Section {
                    NavigationLink {
                        ProfilesView(model: model)
                    } label: {
                        LabeledContent(ProfilesCopy.title, value: activeProfileName)
                    }
                }
            } else {
                activeProfileSection
            }
            if let model, model.offersControlIQSettings {
                // A pump whose Control-IQ is set from the phone keeps it here with its other settings, after the
                // profiles it needs, as Tandem's Mobi app lists it.
                Section {
                    NavigationLink {
                        ControlIQSettingsView(model: model)
                    } label: {
                        LabeledContent(ControlIQSettingsCopy.title, value: controlIQState(model))
                    }
                }
            }
            if let model, model.offersQuickBolus {
                // The pump button's quick bolus, after Control-IQ and before the limits, as Tandem's Mobi app lists
                // it. The settings are read as this screen opens, and again as their own screen opens.
                Section {
                    NavigationLink {
                        QuickBolusView(model: model)
                    } label: {
                        LabeledContent(
                            QuickBolusCopy.title,
                            value: model.quickBolusSettings.map(QuickBolusCopy.summary) ?? PumpDisplay.unknown)
                    }
                }
            }
            sections
        }
        .navigationTitle("Pump settings")
        // One small read, so the quick bolus row says what the pump has at once rather than nothing until its own
        // screen has been opened.
        .task {
            if let model, model.offersQuickBolus { await model.refreshQuickBolusSettings() }
        }
    }

    /// On or off as the pump last reported Control-IQ's settings.
    private func controlIQState(_ model: AppModel) -> String {
        guard let settings = model.controlIQSettings else { return PumpDisplay.unknown }
        return settings.enabled ? ControlIQSettingsCopy.on : ControlIQSettingsCopy.off
    }

    private var activeProfileName: String {
        guard let profile else { return PumpDisplay.unknown }
        return profile.name.isEmpty ? "—" : profile.name
    }

    private var activeProfileSection: some View {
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
        } header: {
            Text("Active profile")
        } footer: {
            if profile == nil { Text("Read from the pump once it connects.") }
        }
    }

    @ViewBuilder private var sections: some View {
        Section("Limits") {
            if let model, model.offersDeliveryLimits {
                // A pump whose limits are set from the phone opens their screen from the rows that show them.
                NavigationLink {
                    DeliveryLimitsView(model: model)
                } label: {
                    VStack(spacing: 6) { limitRows }
                }
            } else {
                limitRows
            }
        }
        Section("Alerts and reminders") {
            if let model, model.offersPumpAlerts {
                // A pump whose alerts are set from the phone keeps them here with its other settings; their screens
                // show the low insulin alert, Auto-Off and the snooze, so they aren't shown twice.
                NavigationLink {
                    PumpAlertsView(model: model)
                } label: {
                    Text(PumpAlertsCopy.title)
                }
            } else {
                LabeledContent("Low insulin alert", value: display.lowInsulinAlert ?? PumpDisplay.unknown)
                LabeledContent("Auto-Off", value: display.autoOff ?? PumpDisplay.unknown)
                if let snooze = display.alertSnooze { LabeledContent("Alert snooze", value: snooze) }
            }
            if let model, model.offersSleepSchedules {
                NavigationLink {
                    SleepSchedulesView(model: model)
                } label: {
                    LabeledContent(SleepScheduleCopy.title, value: model.sleepSchedulesSummary)
                }
            } else {
                LabeledContent("Sleep schedule", value: display.sleepSchedule ?? PumpDisplay.unknown)
            }
        }
        Section {
            LabeledContent("Pump time", value: display.pumpClock(in: timeZone) ?? PumpDisplay.unknown)
            if let model, model.offersPumpInfo {
                // A pump with no screen shows its serial and software nowhere else; after its clock, as Tandem's
                // Mobi app lists them.
                NavigationLink {
                    PumpInfoView(model: model)
                } label: {
                    Text(PumpInfoCopy.title)
                }
            }
        } footer: {
            if model?.offersPumpAlerts == true, model?.offersDeliveryLimits == true,
                model?.offersControlIQSettings == true, model?.offersQuickBolus == true
            {
                Text(
                    "These are the pump's own settings, as it last reported them. The personal profiles, "
                        + "Control-IQ, quick bolus, the limits, the alerts, reminders and sounds and the sleep "
                        + "schedules change here.")
            } else if model?.offersPumpAlerts == true, model?.offersDeliveryLimits == true,
                model?.offersControlIQSettings == true
            {
                Text(
                    "These are the pump's own settings, as it last reported them. The personal profiles, "
                        + "Control-IQ, the limits, the alerts, reminders and sounds and the sleep schedules change "
                        + "here.")
            } else if model?.offersPumpAlerts == true, model?.offersDeliveryLimits == true {
                Text(
                    "These are the pump's own settings, as it last reported them. The personal profiles, the "
                        + "limits, the alerts, reminders and sounds and the sleep schedules change here.")
            } else if model?.offersPumpAlerts == true {
                Text(
                    "These are the pump's own settings, as it last reported them. The personal profiles, the "
                        + "alerts, reminders and sounds and the sleep schedules change here; the limits don't.")
            } else if model?.offersProfiles == true {
                Text(
                    "These are the pump's own settings, as it last reported them. Only the personal profiles "
                        + "and the sleep schedules change here.")
            } else if model?.offersSleepSchedules == true {
                Text(
                    "These are the pump's own settings, as it last reported them. Only the sleep schedules "
                        + "change here.")
            } else {
                Text("These are the pump's own settings, as it last reported them. faBolus doesn't change them.")
            }
        }
    }

    @ViewBuilder private var limitRows: some View {
        LabeledContent("Max bolus", value: display.maxBolusSetting ?? PumpDisplay.unknown)
        LabeledContent("Max basal", value: display.maxBasal ?? PumpDisplay.unknown)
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
