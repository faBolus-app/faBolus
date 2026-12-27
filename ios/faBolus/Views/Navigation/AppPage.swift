import PhoneApp
import SwiftUI
import faBolusCore

/// A page that a row, a settings search result or a link from another page opens. The Pump tab's pages change the
/// pump; the Settings tab's change only the app.
enum AppPage: Hashable {
    // Settings
    case alerts, lowAlerts, highAlerts, sensorAlerts, pumpProblemAlerts
    case bolusResults, pumpConnection, backupUrgentLow, checks, missedMeal, bedtimeCheck, otherNotices
    case alertsWhileQuiet, repeats, permissions, stillAlerting
    case bolus, whereToBolus
    case display, oldReadings, lockScreen, widgets
    case devices, garmin, watchClock, appleWatch, mac, hue, nightscout
    /// One paired Mac, by its slot.
    case oneMac(Int)
    case focus, focusSetup, workouts, siri
    case help, setup, backup, pumpRestore, deleteData
    // Pump
    case profiles, controlIQ, limits, buttonBolus, sleepSchedules, tempRate, cartridge
    case pumpSounds, pumpReminders, pumpCGMAlerts, siteReminder, pumpAlertSettings
    case cgmSensor, backupCGM, pumpDetails
    // Home
    case openAlerts

    /// The tab the page belongs to, where a link from another tab opens it.
    var tab: AppTab {
        switch self {
        case .profiles, .controlIQ, .limits, .buttonBolus, .sleepSchedules, .tempRate, .cartridge, .pumpSounds,
            .pumpReminders, .pumpCGMAlerts, .siteReminder, .pumpAlertSettings, .cgmSensor, .backupCGM, .pumpDetails:
            return .pump
        case .openAlerts: return .home
        default: return .settings
        }
    }
}

/// The five tabs, the same for every pump.
enum AppTab: Hashable { case home, bolus, pump, history, settings }

/// Which tab shows and the pages open in the ones that have pages.
@MainActor @Observable
final class AppNavigation {
    var tab = AppTab.home
    var home: [AppPage] = []
    var pump: [AppPage] = []
    var settings: [AppPage] = []

    /// Opens `page` in its own tab, from anywhere.
    func open(_ page: AppPage) {
        switch page.tab {
        case .home: home = [page]
        case .pump: pump = [page]
        default: settings = [page]
        }
        tab = page.tab
    }
}

/// `page`'s screen.
struct AppPageView: View {
    let page: AppPage
    @Bindable var model: AppModel

    var body: some View {
        switch page {
        case .alerts, .lowAlerts, .highAlerts, .sensorAlerts, .pumpProblemAlerts, .bolusResults, .pumpConnection,
            .backupUrgentLow, .checks, .missedMeal, .bedtimeCheck, .otherNotices, .alertsWhileQuiet, .repeats,
            .permissions, .stillAlerting:
            alertPage
        case .bolus, .whereToBolus, .display, .oldReadings, .lockScreen, .widgets, .devices, .garmin, .watchClock,
            .appleWatch, .mac, .oneMac, .hue, .nightscout, .focus, .focusSetup, .workouts, .siri, .help, .setup,
            .backup, .pumpRestore, .deleteData:
            settingsPage
        default:
            pumpPage
        }
    }

    @ViewBuilder private var alertPage: some View {
        switch page {
        case .lowAlerts: GlucoseAlertsView(model: model, topic: .low)
        case .highAlerts: GlucoseAlertsView(model: model, topic: .high)
        case .sensorAlerts: GlucoseAlertsView(model: model, topic: .sensor)
        case .pumpProblemAlerts: PumpProblemAlertsView(model: model)
        case .bolusResults: BolusResultAlertsView(model: model)
        case .pumpConnection: PumpConnectionAlertsView(model: model)
        case .backupUrgentLow: BackupUrgentLowView(model: model)
        case .checks: ChecksView(model: model)
        case .missedMeal: MissedMealSettingsView(model: model)
        case .bedtimeCheck: BedtimeCheckSettingsView(model: model)
        case .otherNotices: OtherNoticesView(model: model)
        case .alertsWhileQuiet: QuietModeSettingsView(model: model)
        case .repeats: AlertRepeatSettingsView(model: model)
        case .permissions: AlertPermissionsView(model: model)
        case .stillAlerting: StillAlertingView(model: model)
        default: AlertsSettingsView(model: model)
        }
    }

    @ViewBuilder private var settingsPage: some View {
        switch page {
        case .bolus: BolusSettingsView(model: model)
        case .whereToBolus: WhereToBolusView(model: model)
        case .display: DisplaySettingsView(settings: model.settings, offersAlertLevels: model.offersChartAlertLevels)
        case .oldReadings: FreshnessSettingsView(settings: model.settings)
        case .lockScreen: LiveActivitySettingsView(settings: model.settings)
        case .widgets: WidgetsHelpView()
        case .devices: ConnectedDevicesView(model: model)
        case .garmin: GarminSettingsView(model: model)
        case .watchClock: WatchClockSettingsView(settings: model.settings)
        case .appleWatch: AppleWatchSettingsView(model: model)
        case .mac: MacSettingsView(model: model)
        case .oneMac(let slot): MacPageView(model: model, slot: slot)
        case .hue: HueLightsSettingsView(hue: model.hueLights)
        case .nightscout: NightscoutSettingsView(model: model)
        case .focus: FocusShortcutsView(model: model)
        case .focusSetup: FocusSetupView(model: model)
        case .workouts: WorkoutsGuideView()
        case .siri: SiriGuideView(model: model)
        case .setup: SetupStepsView(model: model)
        case .backup: BackupView(model: model)
        case .pumpRestore: PumpRestoreView(model: model)
        case .deleteData: DeleteDataView(model: model)
        default: HelpDataView(model: model)
        }
    }

    @ViewBuilder private var pumpPage: some View {
        switch page {
        case .profiles:
            if model.offersProfiles {
                ProfilesView(model: model)
            } else {
                ActiveProfileView(display: model.pumpDisplay(now: model.now))
            }
        case .controlIQ: ControlIQSettingsView(model: model)
        case .limits: DeliveryLimitsView(model: model)
        case .buttonBolus: QuickBolusView(model: model)
        case .sleepSchedules: SleepSchedulesView(model: model)
        case .tempRate: TempBasalView(model: model)
        case .cartridge: ChangeCartridgeView(model: model)
        case .pumpAlertSettings: PumpAlertsHubView(model: model)
        case .pumpSounds: PumpSoundsView(model: model)
        case .pumpReminders: PumpAlertsView(model: model)
        case .pumpCGMAlerts: PumpCGMAlertsView(model: model)
        case .siteReminder: SiteReminderView(model: model)
        case .cgmSensor: PumpCGMView(model: model)
        case .backupCGM: BackupCGMView(model: model)
        case .openAlerts: AlertsScreenView(model: model)
        default: PumpDetailsView(model: model)
        }
    }
}

/// A row that opens `page`, with its value or a line about it.
struct PageRow: View {
    let title: String
    let page: AppPage
    var value: String?
    var note: String?
    var icon: Image?

    init(_ title: String, _ page: AppPage, value: String? = nil, note: String? = nil, icon: Image? = nil) {
        self.title = title
        self.page = page
        self.value = value
        self.note = note
        self.icon = icon
    }

    init(_ title: String, _ page: AppPage, symbol: String) {
        self.init(title, page, icon: Image(systemName: symbol))
    }

    var body: some View {
        NavigationLink(value: page) {
            if let icon {
                Label {
                    text
                } icon: {
                    icon
                }
            } else {
                text
            }
        }
    }

    @ViewBuilder private var text: some View {
        if let value {
            LabeledContent {
                Text(value)
            } label: {
                Text(title)
                if let note { Text(note) }
            }
        } else if let note {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Text(title)
        }
    }
}

extension View {
    /// Opens every `AppPage` pushed onto the navigation stack this is in.
    func opensAppPages(_ model: AppModel) -> some View {
        navigationDestination(for: AppPage.self) { AppPageView(page: $0, model: model) }
    }
}
