import Alerts
import PhoneApp
import SwiftUI
import faBolusCore

/// The tabs: Dashboard, Bolus, Actions, Alerts, Logbook, Settings, never more than five at once. The Bolus tab is
/// there only when the phone may bolus this pump (not read-only, and a model that takes a dose or none paired yet);
/// the Actions tab only for a pump with no screen of its own, whose actions have nowhere else to be. With Actions
/// there's no room for Logbook, which Settings then opens as History: a sixth tab would make iOS add a "More" tab,
/// whose navigation bar wraps Settings' own and shows two back buttons.
struct RootView: View {
    @Bindable var model: AppModel
    @State private var selection = Tab.dashboard

    enum Tab: Hashable { case dashboard, bolus, actions, alerts, logbook, settings }

    var body: some View {
        // Read here, in the body, so a change re-renders and the cover and sheet follow it.
        let showOnboarding = model.launched && !model.settings.hasCompletedOnboarding && model.pairing == nil
        let showDisclosure =
            model.launched && model.settings.hasCompletedOnboarding
            && !model.settings.notificationDisclosureShown
        return TabView(selection: $selection) {
            DashboardView(model: model)
                .tabItem { Label("Dashboard", systemImage: "gauge.with.dots.needle.bottom.50percent") }.tag(
                    Tab.dashboard)
            if showsBolus {
                NavigationStack { BolusEntryView(model: model) }
                    .tabItem { Label("Bolus", systemImage: "drop.fill") }.tag(Tab.bolus)
            }
            if model.offersActionsTab {
                ActionsView(model: model)
                    .tabItem { Label("Actions", systemImage: "slider.horizontal.3") }.tag(Tab.actions)
            }
            AlertsScreenView(model: model)
                .tabItem { Label("Alerts", systemImage: "bell.fill") }
                .badge(model.display.alerts?.value.count ?? 0).tag(Tab.alerts)
            if Self.showsLogbookTab(model) {
                LogbookView(model: model)
                    .tabItem { Label("Logbook", systemImage: "clock.arrow.circlepath") }.tag(Tab.logbook)
            }
            SettingsView(model: model)
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }.tag(Tab.settings)
        }
        .onChange(of: model.openBolusRequested) { _, requested in
            guard requested else { return }
            if showsBolus {
                selection = .bolus
            } else {
                // No bolus screen to take a missed-meal pre-fill: it goes, rather than fill a later opening.
                _ = model.takeBolusPrefill()
            }
            model.openBolusRequested = false
        }
        .onChange(of: showsBolus) { _, shows in
            if !shows, selection == .bolus { selection = .dashboard }
        }
        .onChange(of: model.offersActionsTab) { _, shows in
            if !shows, selection == .actions { selection = .dashboard }
        }
        .onChange(of: Self.showsLogbookTab(model)) { _, shows in
            if !shows, selection == .logbook { selection = .dashboard }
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
        .sheet(
            isPresented: .init(
                get: { showDisclosure }, set: { if !$0 { model.settings.notificationDisclosureShown = true } })
        ) {
            NotificationDisclosureView { model.settings.notificationDisclosureShown = true }
        }
    }

    private var pumpMessage: PumpMessage? {
        model.malfunctionScreen.map(PumpMessage.malfunction) ?? model.alarmScreen.map(PumpMessage.alarm)
    }

    private var showsBolus: Bool { model.showsBolusTab }

    /// Logbook is a tab while five tabs fit (iPhone moves a sixth into a "More" tab, whose own navigation bar nests
    /// around the tab's); otherwise it's History at the top of Settings.
    static func showsLogbookTab(_ model: AppModel) -> Bool { !(model.offersActionsTab && model.showsBolusTab) }
}

/// Shown once, after onboarding: what faBolus's notifications are and aren't.
struct NotificationDisclosureView: View {
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "bell.badge").font(.system(size: 48)).foregroundStyle(.tint).accessibilityHidden(true)
            Text("About faBolus notifications").font(.title2).bold()
            Text(
                "Your pump sounds its own alarms and alerts, with or without a paired phone. A t:slim also shows them on its screen. That's what keeps you safe. faBolus mirrors the pump's alerts here but doesn't replace them, and adds its own for a few things only it can see, like a bolus whose outcome is unknown."
            )
            .foregroundStyle(.secondary)
            Text(
                "Bolus results, a pump that stays disconnected and the backup urgent low can break through Focus when iOS allows it. Turn each kind on or off in Settings → Alerts & sounds."
            )
            .foregroundStyle(.secondary)
            Spacer()
            Button("Got it", action: onDismiss).buttonStyle(.borderedProminent)
        }
        .padding()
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
