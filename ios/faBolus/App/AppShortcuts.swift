import AppIntents

/// The actions Siri and Shortcuts offer without any setup, with their phrases. iOS takes at most 10, so the
/// other read-only actions (battery, basal, Control-IQ, the pump connection, the CGM, the readings) are in
/// the Shortcuts app without a phrase of their own. So are the actions that start and stop Exercise and Sleep
/// and set the pump's sounds, which also keeps a write to the pump from running off a phrase nobody set up.
struct FaBolusShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetGlucoseIntent(),
            phrases: [
                "What's my glucose in \(.applicationName)", "Check my glucose in \(.applicationName)",
                "\(.applicationName) glucose", "What's my blood sugar in \(.applicationName)"
            ],
            shortTitle: "Glucose", systemImageName: "drop.fill")
        AppShortcut(
            intent: GetStatusIntent(),
            phrases: ["\(.applicationName) status", "How's my pump in \(.applicationName)"],
            shortTitle: "Status", systemImageName: "heart.text.square")
        AppShortcut(
            intent: GetInsulinOnBoardIntent(),
            phrases: [
                "How much active insulin do I have in \(.applicationName)", "\(.applicationName) insulin on board",
                "What's my IOB in \(.applicationName)"
            ],
            shortTitle: "Active Insulin", systemImageName: "syringe")
        AppShortcut(
            intent: GetLastBolusIntent(),
            phrases: ["When was my last bolus in \(.applicationName)", "\(.applicationName) last bolus"],
            shortTitle: "Last Bolus", systemImageName: "clock.arrow.circlepath")
        AppShortcut(
            intent: GetTimeInRangeIntent(),
            phrases: ["What's my time in range in \(.applicationName)", "\(.applicationName) time in range"],
            shortTitle: "Time in Range", systemImageName: "chart.bar.fill")
        AppShortcut(
            intent: GetAlertsIntent(),
            phrases: ["\(.applicationName) alerts", "Are there any alerts in \(.applicationName)"],
            shortTitle: "Alerts", systemImageName: "exclamationmark.triangle")
        AppShortcut(
            intent: GetInsulinRemainingIntent(),
            phrases: [
                "How much insulin is left in \(.applicationName)", "\(.applicationName) insulin remaining"
            ],
            shortTitle: "Insulin Remaining", systemImageName: "cross.vial")
        AppShortcut(
            intent: TurnOnLiveActivityIntent(),
            phrases: ["Turn on the \(.applicationName) Live Activity", "Show the \(.applicationName) Live Activity"],
            shortTitle: "Live Activity On", systemImageName: "rectangle.badge.checkmark")
        AppShortcut(
            intent: TurnOffLiveActivityIntent(),
            phrases: ["Turn off the \(.applicationName) Live Activity", "Hide the \(.applicationName) Live Activity"],
            shortTitle: "Live Activity Off", systemImageName: "rectangle.badge.xmark")
        AppShortcut(
            intent: GetLiveActivityIntent(),
            phrases: ["Is the \(.applicationName) Live Activity on"],
            shortTitle: "Live Activity Status", systemImageName: "questionmark.circle")
    }
}
