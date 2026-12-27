import MacContent
import RemoteContent
import PeerLink
import RemoteProtocol
import ServiceManagement
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case menuBar = "Menu bar"
    case panel = "Panel"
    case alerts = "Alerts"
    case iPhone = "iPhone"
    case general = "General"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .menuBar: return "menubar.rectangle"
        case .panel: return "rectangle.on.rectangle"
        case .alerts: return "bell"
        case .iPhone: return "iphone"
        case .general: return "gearshape"
        }
    }
}

/// One page of the settings window; `SettingsWindow` has the toolbar that picks it.
struct SettingsView: View {
    static let size = CGSize(width: 520, height: 520)
    let model: MacModel
    let page: SettingsPage

    var body: some View {
        Group {
            switch page {
            case .menuBar: MenuBarSettings(model: model)
            case .panel: PanelSettings(settings: model.settings)
            case .alerts: AlertSettings(model: model)
            case .iPhone: IPhoneSettings(model: model)
            case .general: GeneralSettings()
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

/// Values chosen from a list, in the user's order: the ones shown first, dragged to reorder, then the rest.
struct ChosenList<Value: Hashable>: View {
    let all: [Value]
    let label: (Value) -> String
    @Binding var chosen: [Value]
    var keepsOne = false

    var body: some View {
        List {
            Section("Shown") {
                ForEach(chosen, id: \.self) { value in
                    HStack {
                        Button {
                            chosen.removeAll { $0 == value }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.plain).disabled(keepsOne && chosen.count == 1)
                        .accessibilityLabel("Remove \(label(value))")
                        Text(label(value))
                        Spacer()
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                }
                .onMove { chosen.move(fromOffsets: $0, toOffset: $1) }
            }
            Section("Not shown") {
                ForEach(all.filter { !chosen.contains($0) }, id: \.self) { value in
                    HStack {
                        Button {
                            chosen.append(value)
                        } label: {
                            Image(systemName: "plus.circle.fill").foregroundStyle(.green)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Add \(label(value))")
                        Text(label(value)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct MenuBarSettings: View {
    let model: MacModel

    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Now") {
                Text(AttributedString(StatusItemController.title(model.menuBar, colors: settings.colorsGlucose)))
            }
            ChosenList(
                all: MenuBarValue.allCases, label: \.label, chosen: $settings.menuBar, keepsOne: true)
            Toggle("Color the glucose by its range", isOn: $settings.colorsGlucose)
            Text(
                "Drag to change the order. macOS hides a menu bar item that doesn't fit, so choose fewer values if yours disappears. An old reading is always gray, with its age."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }
}

private struct PanelSettings: View {
    @Bindable var settings: MacSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Size", selection: $settings.isSlim) {
                Text("Full Size").tag(false)
                Text("Slim").tag(true)
            }
            .pickerStyle(.segmented).fixedSize()
            Text("Slim is the size of the iPhone's Live Activity. Alerts, Chart and Details are in its gear menu.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Rows in Details").font(.headline)
            ChosenList(all: DetailToken.allCases, label: \.label, chosen: $settings.details)
            Text("Glucose range, plot style and how long a value counts as current are the iPhone's settings.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(20)
    }
}

private struct AlertSettings: View {
    let model: MacModel

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Notify me on this Mac", isOn: $settings.notifiesAlerts)
                    .onChange(of: settings.notifiesAlerts) { model.askToNotify() }
                if settings.notifiesAlerts, model.notifier.isBlocked {
                    Label(
                        "macOS isn't letting faBolus notify you. Allow it in System Settings › Notifications › faBolus.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.orange)
                }
            } footer: {
                Text(
                    "Which alerts there are is set in faBolus on the iPhone. The iPhone stays the alarm: this Mac only hears of an alert while the iPhone is in range and faBolus is running on it."
                )
            }
            Section("Seeing each alert twice?") {
                Text(
                    "Your Mac may show the iPhone's own notifications too. Turn this one off, or turn off faBolus under System Settings › Notifications › Allow notifications from iPhone."
                )
                Button("Open Notifications settings") { SystemSettings.openNotifications() }
            }
            LiveActivityGuide(settings: settings)
        }
        .formStyle(.grouped)
        // Allowed or not may have changed in System Settings since.
        .onAppear { model.askToNotify() }
    }
}

/// The iPhone's Live Activity in the Mac's menu bar shows what this app does. No app can keep its own off the Mac
/// alone, so the switch is the user's.
struct LiveActivityGuide: View {
    @Bindable var settings: MacSettings

    var body: some View {
        Section("Two faBolus items in the menu bar?") {
            Text(
                "One is the iPhone's Live Activity, which macOS shows by itself. Only you can turn it off on the Mac:"
            )
            if #available(macOS 27.3, *) {
                Text("System Settings › Menu Bar › Live Activities: turn off faBolus. It stays on your iPhone.")
            } else {
                Text(
                    "System Settings › Notifications › Allow notifications from iPhone: turn off Allow Live Activities from iPhone. This hides every iPhone app's Live Activities on this Mac. They stay on your iPhone."
                )
            }
            HStack {
                Button("Open System Settings") {
                    if #available(macOS 27.3, *) { SystemSettings.open() } else { SystemSettings.openNotifications() }
                }
                // Shown beside the paired iPhone until the user has seen to it, and always under Alerts.
                if !settings.seenLiveActivityGuide { Button("Done") { settings.seenLiveActivityGuide = true } }
            }
        }
    }
}

enum SystemSettings {
    /// The Notifications pane where macOS takes the address, else System Settings itself: Apple documents no address
    /// for a pane, so the steps are always written beside the button too.
    static func openNotifications() {
        let pane = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
        if !NSWorkspace.shared.open(pane) { open() }
    }

    static func open() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app")) }
}

private struct IPhoneSettings: View {
    let model: MacModel
    @State private var confirmForget = false

    var body: some View {
        Form {
            if let progress = model.link.pairing {
                Section("Pair an iPhone") {
                    PairingSteps(
                        progress: progress, problem: model.link.bluetoothProblem, accept: model.link.acceptCode,
                        again: begin, cancel: model.link.endPairing)
                }
            } else if let peer = model.link.peer {
                if !model.settings.seenLiveActivityGuide { LiveActivityGuide(settings: model.settings) }
                Section {
                    LabeledContent("iPhone", value: peer.peerName)
                    LabeledContent("Link", value: model.linkText)
                    Button("Pair another iPhone") { begin() }
                    Button("Forget this iPhone", role: .destructive) { confirmForget = true }
                } footer: {
                    Text("Over Bluetooth, encrypted, within about a room. This Mac never talks to the pump.")
                }
            } else {
                Section {
                    Button("Pair an iPhone") { begin() }
                    if let problem = model.link.bluetoothProblem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                } footer: {
                    Text("Have your iPhone beside this Mac, with faBolus open at Settings › Connected devices › Mac.")
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Forget this iPhone?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { model.link.forget() }
        } message: {
            Text("This Mac shows nothing more from it until you pair it again.")
        }
        // Leaving the page before both have said yes keeps nothing.
        .onDisappear { model.link.endPairing() }
    }

    private func begin() { model.link.beginPairing(name: Host.current().localizedName ?? "Mac") }
}

/// Pairing, step by step.
struct PairingSteps: View {
    let progress: PairingProgress
    let problem: String?
    let accept: () -> Void
    let again: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            switch progress {
            case .looking:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("On your iPhone, open faBolus › Settings › Connected devices › Mac and tap Pair a Mac.")
                }
            case .compare(let code, let name):
                Text("Does \(name) show this code?")
                digits(code)
                Button("Yes, they match") { accept() }.buttonStyle(.borderedProminent)
                Text("If the codes differ, click Cancel. Someone else's device may be answering.")
                    .font(.callout).foregroundStyle(.secondary)
            case .waitingForOther(let code):
                digits(code)
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Now say yes on the iPhone.")
                }
            case .failed(let why):
                Label(why, systemImage: "xmark.octagon").foregroundStyle(.red)
                Button("Try again") { again() }.buttonStyle(.borderedProminent)
            }
            Button("Cancel") { cancel() }
        }
    }

    private func digits(_ code: String) -> some View {
        Text(code.prefix(3) + " " + code.suffix(3))
            .font(.system(size: 36, weight: .semibold, design: .monospaced))
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }
}

private struct GeneralSettings: View {
    @State private var status = SMAppService.mainApp.status
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                // On while macOS waits for the user to approve it too: it has been asked for.
                Toggle(
                    "Open at login",
                    isOn: Binding(
                        get: { status == .enabled || status == .requiresApproval }, set: { open(atLogin: $0) }))
                if failed || status == .requiresApproval {
                    Text(
                        failed
                            ? "macOS didn't take the change. Try System Settings › General › Login Items."
                            : "Allow faBolus in System Settings › General › Login Items."
                    )
                    .foregroundStyle(.orange)
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Section {
                LabeledContent("Version", value: MacModel.version)
                Text(
                    "faBolus is experimental software, not a medical device and not FDA-cleared. Check every value against your pump."
                )
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { status = SMAppService.mainApp.status }
    }

    private func open(atLogin on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            failed = false
        } catch {
            failed = true
        }
        status = SMAppService.mainApp.status
        // Registering throws when it only waits for the user, which has its own words.
        if status == .requiresApproval { failed = false }
    }
}
