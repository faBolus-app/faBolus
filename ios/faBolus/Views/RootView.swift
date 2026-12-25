import Alerts
import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The tabs: Home, Bolus, Pump, History and Settings, the same five for every pump and before one is paired, so nothing
/// moves as a pump connects. The Pump tab changes the pump; Settings changes only the app.
struct RootView: View {
    @Bindable var model: AppModel
    @State private var navigation = AppNavigation()

    var body: some View {
        // Read here, in the body, so a change re-renders and the cover and sheet follow it.
        let showOnboarding = model.launched && !model.settings.hasCompletedOnboarding && model.pairing == nil
        let showDisclosure =
            model.launched && model.settings.hasCompletedOnboarding && !model.pairingSheetUp && pumpMessage == nil
            && (!model.settings.notificationDisclosureShown || model.owesScreenlessNote)
        let showSetup = model.launched && !model.pairingSheetUp && owesSetup && pumpMessage == nil
        return TabView(selection: $navigation.tab) {
            HomeView(model: model, navigation: navigation)
                .tabItem { Label("Home", systemImage: "house.fill") }
                .badge(model.display.alerts?.value.count ?? 0).tag(AppTab.home)
            BolusTabView(model: model)
                .tabItem {
                    Label {
                        Text("Bolus")
                    } icon: {
                        StatusFigure.bolus.symbol
                    }
                }
                .tag(AppTab.bolus)
            PumpTabView(model: model, navigation: navigation)
                .tabItem {
                    Label {
                        Text("Pump")
                    } icon: {
                        PumpFigure(model.pairing?.model ?? .unknown).symbol
                    }
                }
                .tag(AppTab.pump)
            HistoryView(model: model)
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }.tag(AppTab.history)
            SettingsView(model: model, navigation: navigation)
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }.tag(AppTab.settings)
        }
        .environment(navigation)
        .onChange(of: model.openBolusRequested) { _, requested in
            guard requested else { return }
            navigation.tab = .bolus
            // No entry to take a missed-meal pre-fill: it goes, rather than fill a later opening.
            if !model.showsBolusTab { _ = model.takeBolusPrefill() }
            model.openBolusRequested = false
        }
        .fullScreenCover(isPresented: .init(get: { showOnboarding }, set: { _ in })) {
            ConnectPumpOnboardingView(model: model)
        }
        // A pump with no screen has nowhere else to say it has stopped, or that it alarms. On its own view, as one
        // view presents one cover; onboarding needs no pump paired, so the two never meet. One cover for both, a
        // malfunction's message first: closing it with an alarm waiting puts the alarm in its place, where a second
        // cover could be refused while the first is still going.
        .background {
            Color.clear.fullScreenCover(item: .init(get: { pumpMessage }, set: { _ in })) {
                PumpMessageView(model: model, message: $0)
            }
        }
        // One sheet for both: the note, then after a first pairing the steps in its place, where a second sheet could be
        // refused while the first is still going. Neither while the pump has something to say full screen: the sheet would
        // hold that back. It returns after, so closing for it isn't the user closing it.
        .sheet(
            isPresented: .init(
                get: { showDisclosure || showSetup },
                set: { shown in
                    guard !shown, pumpMessage == nil else { return }
                    if showDisclosure { disclosed() } else { setUp() }
                })
        ) {
            if showDisclosure {
                NotificationDisclosureView(
                    pumpHasNoScreen: model.pumpHasNoScreen,
                    asksNext: model.alertSnapshot?.permission.authorization ?? .notDetermined == .notDetermined
                ) { disclosed() }
                // A swipe would close the steps too, unseen.
                .interactiveDismissDisabled(owesSetup)
            } else {
                SetupStepsSheet(model: model) { setUp() }
            }
        }
    }

    private var owesSetup: Bool { model.pairing != nil && !model.settings.setupStepsShown }
    private func setUp() { model.settings.setupStepsShown = true }

    /// The note was read: iOS asks now, with the reason fresh. Closed another way counts the same, once.
    private func disclosed() {
        let screenless = model.owesScreenlessNote
        guard !model.settings.notificationDisclosureShown || screenless else { return }
        model.settings.notificationDisclosureShown = true
        // Now, not after iOS's question: until it is set the note is owed and would open again.
        if screenless { model.settings.screenlessNoteShown = true }
        Task {
            await AppDelegate.askToNotify()
            // Its alarms sound on this phone, which iOS asks about apart.
            if screenless { await model.screenlessNoteRead() }
        }
    }

    private var pumpMessage: PumpMessage? {
        model.malfunctionScreen.map(PumpMessage.malfunction) ?? model.alarmScreen.map(PumpMessage.alarm)
    }
}

/// Shown once, after onboarding and before iOS asks to allow them: what faBolus's notifications are and aren't.
struct NotificationDisclosureView: View {
    /// The pump's alerts can only be read and cleared on this phone.
    var pumpHasNoScreen = false
    /// iOS hasn't asked yet, and does as this closes.
    var asksNext = true
    let onDismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "bell.badge").font(.system(size: 48)).foregroundStyle(.tint)
                    .accessibilityHidden(true).padding(.top, 40)
                Text("About faBolus notifications").font(.title2).bold().multilineTextAlignment(.center)
                Text(
                    pumpHasNoScreen
                        ? "Your pump sounds its own alarms, with or without this phone. That’s what keeps you safe. It has "
                            + "no screen, so you read and clear them here. faBolus adds a few of its own, like a bolus "
                            + "whose outcome is unknown."
                        : "Your pump sounds its own alarms, with or without this phone. That’s what keeps you safe. "
                            + "faBolus repeats them here but doesn’t replace them, and adds a few of its own, like a "
                            + "bolus whose outcome is unknown."
                )
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                Text(
                    (asksNext ? "Next, iPhone asks to allow them. " : "")
                        + (pumpHasNoScreen
                            ? "In Settings › Alerts you can change faBolus’s own."
                            : "You can change each kind in Settings › Alerts.")
                )
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: onDismiss) { Text("Continue").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).padding()
        }
    }
}

/// What a pump with no screen of its own says full screen.
private enum PumpMessage: Identifiable {
    case malfunction(PumpAlert)
    case alarm(FullScreenAlarm)

    var id: String {
        switch self {
        case .malfunction(let alert): return "malfunction-\(alert.id)"
        case .alarm(let alarm): return "alarm-\(alarm.id)"
        }
    }
}

private struct PumpMessageView: View {
    let model: AppModel
    let message: PumpMessage

    var body: some View {
        switch message {
        case .malfunction(let alert):
            MalfunctionScreen(alert: alert) { Task { await model.closeMalfunctionScreen(alert) } }
        case .alarm(let alarm):
            AlarmScreen(alarm: alarm, lastReport: model.alarmLastReport) {
                Task { await model.acknowledgeAlarmScreen(alarm) }
            }
        }
    }
}
