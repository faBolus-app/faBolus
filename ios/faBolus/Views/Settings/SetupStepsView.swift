import Alerts
import PhoneApp
import SwiftUI
import faBolusCore

/// The few things worth setting once a pump is paired, each the page that has it anyway. Shown after the first pairing, and
/// from Help & data. Nothing here has to be done.
struct SetupStepsView: View {
    @Bindable var model: AppModel

    var body: some View {
        List {
            Section {
                PageRow(
                    "Notifications", .permissions, value: notifications,
                    note: model.clearsPumpAlertsHere
                        ? "You clear your pump’s alerts here" : "Your pump’s alerts, here too"
                )
                PageRow(
                    "What alerts you", .alerts,
                    note: model.clearsPumpAlertsHere
                        ? "Some of your pump’s alerts can’t be turned off" : "Choose which of your pump’s to show here")
            }
            if let waiting = model.waitingPumpRestore {
                Section {
                    PageRow(
                        "Restore the pump’s settings", .pumpRestore,
                        note: "From the backup of \(waiting.madeAt.formatted(date: .abbreviated, time: .omitted))")
                }
            }
            Section {
                PageRow(
                    "Backup CGM", .backupCGM, value: model.backupCGMName ?? "Not set up",
                    note: "When the pump has no glucose")
                PageRow(
                    "Live Activity", .lockScreen, value: onOff(model.settings.liveActivityEnabled),
                    note: "Glucose on the Lock Screen")
                PageRow("Connected devices", .devices, note: "Garmin, Mac and Hue lights")
                PageRow(
                    "Backup & restore", .backup, value: model.automaticBackup.isOn ? "Automatic" : "Off",
                    note: "Your settings, for a new iPhone or pump")
            } footer: {
                Text("All optional. Find this again in Settings › Help & data.")
            }
        }
        .navigationTitle("Set up faBolus")
    }

    private var notifications: String {
        switch model.alertSnapshot?.permission.authorization {
        case .authorized: "On"
        case .provisional, .ephemeral: "Delivered quietly"
        case .denied: "Off"
        case .notDetermined, nil: "Not allowed yet"
        }
    }
}

/// The steps as they come up by themselves, after the first pairing.
struct SetupStepsSheet: View {
    @Bindable var model: AppModel
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            SetupStepsView(model: model)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) } }
                .opensAppPages(model)
        }
    }
}
