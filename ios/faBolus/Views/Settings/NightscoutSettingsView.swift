import NightscoutUpload
import PhoneApp
import StatusContent
import SwiftUI
import faBolusCore
import faBolusDesign

/// Nightscout: the user's own site, and which of the pump's records and the backup CGM's readings
/// faBolus copies to it. Nothing on it changes the pump, and nothing comes back from the site. A problem with sending shows here only, never as an alert.
struct NightscoutSettingsView: View {
    @Bindable var model: AppModel
    @State private var address = ""
    @State private var token = ""
    @State private var changingToken = false
    @State private var confirmDisconnect = false

    private var nightscout: NightscoutModel { model.nightscout }
    static let guide = URL(string: "https://fabolus.org/setup/nightscout/")!

    var body: some View {
        Form {
            if let connection = nightscout.connection {
                siteSection(connection)
                choicesSection
                if nightscout.canFill || nightscout.fill != nil { fillSection }
                if connection.refused || changingToken { tokenSection(connection) }
                Section {
                    if !connection.refused && !changingToken {
                        Button("Change the access token") { changingToken = true }
                    }
                    Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                } footer: {
                    Text("What was sent stays on the site.")
                }
            } else {
                connectSection
            }
            Section { Link("Set up your site", destination: Self.guide) }
        }
        .navigationTitle("Nightscout")
        .task { await nightscout.lookAgain() }
        .alert("Disconnect Nightscout?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { Task { await nightscout.disconnect() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("faBolus stops sending and forgets the site and its token. What was sent stays there.")
        }
    }

    // MARK: Connecting

    private var connectSection: some View {
        Section {
            TextField("Site address", text: $address)
                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            tokenField
            saveButton { address }
        } footer: {
            Text(
                "Sends a copy of the pump’s records to your own Nightscout site. Nothing on the site can change the "
                    + "pump, and faBolus shows nothing from it.")
        }
    }

    private func tokenSection(_ connection: NightscoutConnection) -> some View {
        Section("Access token") {
            tokenField
            saveButton { connection.site.address }
        }
    }

    private var tokenField: some View {
        SecureField("Access token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    @ViewBuilder private func saveButton(_ address: @escaping () -> String) -> some View {
        if case .failed(let why) = nightscout.checking { Text(why).foregroundStyle(.orange) }
        Button {
            Task {
                await nightscout.connect(address: address(), token: token)
                guard nightscout.checking == .idle else { return }
                token = ""
                changingToken = false
            }
        } label: {
            if nightscout.checking == .running {
                HStack {
                    ProgressView()
                    Text("Checking…")
                }
            } else {
                Text("Save and check")
            }
        }
        .disabled(nightscout.checking == .running || token.isEmpty || address().isEmpty)
    }

    // MARK: The site

    private func siteSection(_ connection: NightscoutConnection) -> some View {
        Section {
            LabeledContent("Site", value: connection.site.host)
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                LabeledContent("Last sent", value: lastSent)
            }
            if nightscout.report.waiting > 0 {
                LabeledContent("Waiting to be sent", value: "\(nightscout.report.waiting)")
            }
            if connection.snoozesAlarms == true {
                Text(
                    "This site mutes its own glucose alarms for 10 minutes after each new bolus, basal or other record. "
                        + "The setup guide says how to stop that."
                )
                .foregroundStyle(.orange)
            }
            if let problem = nightscout.problem {
                Text(problem).foregroundStyle(.orange)
                if !connection.refused { Button("Try again") { nightscout.tryAgain() } }
            }
        } footer: {
            switch connection.openToAnyone {
            case true?: Text("Anyone with the address can read this site. The setup guide says how to close it.")
            case nil: Text("faBolus couldn’t check whether anyone with the address can read this site.")
            case false?: EmptyView()
            }
        }
    }

    private var lastSent: String {
        guard nightscout.isUploading else { return "Nothing is on" }
        return nightscout.report.acceptedAt.map { SpokenTime.ago($0, now: model.now) } ?? "Nothing yet"
    }

    // MARK: What is sent

    private var choicesSection: some View {
        Section {
            toggle("Boluses and carbs", .bolusesAndCarbs)
            if nightscout.isOn(.bolusesAndCarbs) {
                toggle(
                    "Bolus calculator details", .calculator,
                    "What each bolus was worked out from: glucose, carbs, active insulin, ratios and target.")
            }
            toggle("Basal and stops", .basal)
            toggle("Glucose", .glucose, "The pump’s own readings. Leave it off if your site already gets glucose.")
            if nightscout.isOn(.glucose) {
                toggle(
                    "Backup CGM’s glucose", .backupGlucose,
                    model.chosenBackupSourceID == nil
                        ? "No backup CGM is set up." : "Only for times the pump has no reading.")
            }
            toggle(
                "Pump status and changes", .statusAndChanges,
                "Insulin left, battery, charging, Control-IQ, cartridge, tubing, site, sensor and clock, with the active "
                    + "profile’s name and any temp rate.")
            toggle("Sensor status", .sensor, sensorNote)
            // Only a G6 has one. A switch left on stays in reach.
            if nightscout.isOn(.sensor),
                model.pump.cgmSession?.value.sensor == .g6 || nightscout.isOn(.transmitterID)
            {
                toggle(
                    "Transmitter ID", .transmitterID,
                    "Someone near you could use it to connect to your transmitter. Leave it off if others can read your "
                        + "site.")
            }
            toggle("iPhone battery", .phone, "Shows followers whether this iPhone is running low.")
            toggle("Fingersticks and calibrations", .fingersticks)
            toggle(
                "Exercise and Sleep", .modes,
                "With the range Control-IQ aims for. Also when it starts or stops adjusting your insulin, or can’t give a "
                    + "bolus.")
            toggle(
                "Pump alarms, alerts and reminders", .notices,
                "Such as an occlusion, low insulin or a site change. Not its glucose alerts.")
            toggle("Pump’s glucose alerts", .cgmAlerts, "Highs, lows and sensor alerts the pump raised.")
            toggle("Active profile", .profile, profileNote)
            if nightscout.isOn(.profile) {
                toggle(
                    "Other settings and profiles", .settings,
                    "Limits, Control-IQ’s settings, sleep schedules, low-insulin level and Auto-Off"
                        + (model.offersPumpAlerts
                            ? ", alerts, reminders, sounds, button bolus and the profiles you aren’t using." : "."))
            }
        } header: {
            Text("Send")
        } footer: {
            Text(
                "Each sends from when you turn it on. For earlier days, use Fill in missed records below. After a time offline, up to 7 days catch up"
                    + (nightscout.isOn(.basal) && !nightscout.isOn(.profile)
                        ? ". Without the profile, Nightscout may draw basal wrongly where faBolus has sent none." : ".")
            )
        }
    }

    private var sensorNote: String {
        "Its state, age, time left and last calibration."
            + (nightscout.isOn(.sensor) && nightscout.connection?.showsSensor == false
                ? " Your site doesn’t show most of this yet: add xdripjs to its ENABLE setting." : "")
    }

    private var profileNote: String? {
        switch nightscout.profileProblem {
        case .incomplete: "Not sent: the pump’s active profile has a value that isn’t set."
        case .clocksDiffer: "Waiting: the pump’s clock and this iPhone’s don’t agree."
        case nil: nil
        }
    }

    private func toggle(_ title: String, _ choice: UploadChoices.Choice, _ note: String? = nil) -> some View {
        Toggle(isOn: Binding(get: { nightscout.isOn(choice) }, set: { nightscout.set(choice, on: $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    private var fillSection: some View {
        Section {
            NavigationLink {
                NightscoutFillView(model: model)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fill in missed records")
                    if let fillNote { Text(fillNote).font(.footnote).foregroundStyle(.secondary) }
                }
            }
        } footer: {
            Text("Sends past days your site lacks, read back from the pump’s own log.")
        }
    }

    private var fillNote: String? {
        if nightscout.fillTrouble != nil { return "Waiting to try again" }
        switch nightscout.fill {
        case .reading?: return "Reading the pump’s log…"
        case .checking?: return "Comparing with your site…"
        case .ready?: return "Ready for you to look at"
        case .sending?: return "Sending…"
        case .done?, .failed?, nil: return nil
        }
    }
}
