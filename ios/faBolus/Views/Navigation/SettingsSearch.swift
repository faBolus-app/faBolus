import Foundation
import PhoneApp
import faBolusCore

/// Settings search: every setting, on either tab, found by its name, by where it is, or by a name it had before.
struct SettingsSearch {
    struct Entry: Hashable, Identifiable {
        let title: String
        /// Where it is, as its pages are titled.
        let place: String
        /// Other words that find it: old names, and what people call it.
        var words = ""
        let page: AppPage
        var id: String { place + title }
    }

    /// The settings with every word of `query` in their name, place or other words, the ones named for it first.
    @MainActor static func results(_ query: String, model: AppModel) -> [Entry] {
        matches(query, in: entries(model))
    }

    static func matches(_ query: String, in entries: [Entry]) -> [Entry] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let found = entries.filter { entry in
            words.allSatisfy { has(entry.title, $0) || has(entry.place, $0) || has(entry.words, $0) }
        }
        let named = found.filter { entry in words.allSatisfy { has(entry.title, $0) } }
        return named + found.filter { !named.contains($0) }
    }

    /// Whether a word of `text` starts with `word`: "low" finds "Low glucose" and never "allow".
    private static func has(_ text: String, _ word: String) -> Bool {
        var from = text.startIndex
        while let hit = text.range(
            of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex)
        {
            if hit.lowerBound == text.startIndex { return true }
            let before = text[text.index(before: hit.lowerBound)]
            if !before.isLetter && !before.isNumber { return true }
            from = hit.upperBound
        }
        return false
    }

    /// The settings with every word of `query` that faBolus can't change because the pump has a screen of its own, by
    /// name: told apart from nothing found, which would read as no such setting.
    @MainActor static func onThePump(_ query: String, model: AppModel) -> [Entry] {
        guard model.pairing != nil, !model.pumpHasNoScreen else { return [] }
        return matches(query, in: pumpEntries(model).filter { !$0.offered }.map(\.entry))
    }

    /// What this pump and this phone offer, in the order the pages list them.
    @MainActor static func entries(_ model: AppModel) -> [Entry] {
        alerts(model) + app(model) + (model.pairing == nil ? [] : pump(model)) + [
            Entry(title: "Backup CGM", place: "Pump", words: "dexcom share g6 g7 source transmitter", page: .backupCGM)
        ]
    }

    @MainActor private static func alerts(_ model: AppModel) -> [Entry] {
        var list = [
            Entry(title: "Quiet now", place: "Alerts", words: "quiet mode silent silence mute", page: .alerts),
            Entry(title: "All alerts on or off", place: "Alerts", words: "notifications", page: .alerts),
            Entry(
                title: "Low glucose", place: "Alerts",
                words: "cgm alerts control-iq fixed low falling fast urgent hypo", page: .lowAlerts),
            Entry(
                title: "High glucose", place: "Alerts", words: "cgm alerts control-iq rising fast hyper",
                page: .highAlerts),
            Entry(
                title: "Sensor problems", place: "Alerts", words: "cgm alerts errors no readings",
                page: .sensorAlerts),
            Entry(
                title: "Pump problems & reminders", place: "Alerts",
                words: "alarm malfunction occlusion low insulin battery", page: .pumpProblemAlerts),
            Entry(
                title: "Bolus results", place: "Alerts", words: "not delivered refused unknown", page: .bolusResults),
            Entry(
                title: "Pump connection", place: "Alerts", words: "disconnected unstable delay", page: .pumpConnection),
            Entry(
                title: "Backup CGM urgent low", place: "Alerts", words: "urgent low", page: .backupUrgentLow),
            Entry(title: "Possible missed meal", place: "Alerts", words: "estimate", page: .missedMeal),
            Entry(title: "Bedtime check", place: "Alerts", words: "wake time overnight", page: .bedtimeCheck),
            Entry(title: "Alerts while quiet", place: "Alerts", words: "quiet mode silence", page: .alertsWhileQuiet),
            Entry(
                title: "iPhone permissions", place: "Alerts",
                words: "notifications time sensitive critical alarms silent mode", page: .permissions),
            Entry(title: "Still getting alerts?", place: "Alerts", words: "why beep vibrate", page: .stillAlerting)
        ]
        if !model.otherNotices.isEmpty {
            list.append(
                Entry(
                    title: "Other notices", place: "Alerts", words: "clock shortcut watch updates", page: .otherNotices)
            )
        }
        if model.alertEscalationCeiling > .none {
            list.append(
                Entry(
                    title: "Repeats & alarms", place: "Alerts", words: "repeat until acknowledged critical sounds",
                    page: .repeats))
        }
        return list
    }

    @MainActor private static func app(_ model: AppModel) -> [Entry] {
        var list = [
            Entry(title: "Opens on carbs or units", place: "Bolus", words: "default mode", page: .bolus),
            Entry(title: "Unit step", place: "Bolus", words: "unit increment", page: .bolus),
            Entry(title: "Carb step", place: "Bolus", words: "carb increment", page: .bolus),
            Entry(title: "Show the calculation", place: "Bolus", words: "calculator reasoning", page: .bolus),
            Entry(
                title: "Choose the corrected dose for me", place: "Bolus", words: "auto-accept corrections",
                page: .bolus),
            Entry(title: "Tia mode", place: "Bolus", words: "odd carbs", page: .bolus),
            Entry(
                title: "Where you can bolus", place: "Bolus",
                words: "allow bolusing watch garmin mac live activity lock screen", page: .whereToBolus),
            Entry(
                title: "Largest bolus from other devices", place: "Bolus › Where you can bolus",
                words: "limit remote bolus size", page: .whereToBolus),
            Entry(
                title: "View only", place: "Bolus › Where you can bolus", words: "read-only mode stop bolusing",
                page: .whereToBolus),
            Entry(title: "Status tiles", place: "Display", words: "pills dashboard home reservoir", page: .display),
            Entry(title: "Details rows", place: "Display", words: "dashboard home", page: .display),
            Entry(title: "Statistics", place: "Display", words: "stats average time in range gmi card", page: .display),
            Entry(
                title: "Chart", place: "Display",
                words: "graph plot style floor ceiling range iob insulin bolus basal unit labels alert levels",
                page: .display),
            Entry(title: "Old readings", place: "Display", words: "freshness stale hide after", page: .oldReadings),
            Entry(
                title: "Live Activity", place: "Display", words: "lock screen dynamic island curve chips slim",
                page: .lockScreen),
            Entry(title: "Widgets", place: "Display", words: "home screen", page: .widgets),
            Entry(
                title: "Garmin", place: "Connected devices",
                words: "watch remotes screens complications watch face details rows chart ranges", page: .garmin),
            Entry(
                title: "faBolus clock", place: "Connected devices › Garmin",
                words: "clock screen watch face after sending analog digital dial tick marks date", page: .watchClock),
            Entry(title: "Mac", place: "Connected devices", words: "menu bar pair", page: .mac),
            Entry(title: "Hue lights", place: "Connected devices", words: "philips bridge color night", page: .hue),
            Entry(
                title: "Nightscout", place: "Connected devices",
                words: "upload site token cloud share follow fill missed records",
                page: .nightscout),
            Entry(
                title: "Focus & Shortcuts", place: "Settings",
                words: "quiet during a focus sleep exercise automation filter", page: .focus),
            Entry(title: "Set up a Focus", place: "Focus & Shortcuts", words: "filter ios", page: .focusSetup),
            Entry(title: "Ask Siri", place: "Focus & Shortcuts", words: "shortcuts", page: .siri),
            Entry(
                title: "Help & documentation", place: "Help & data",
                words: "user guide website about", page: .help),
            Entry(title: "Report a problem", place: "Help & data", words: "feedback bug support", page: .help),
            Entry(title: "Set up faBolus", place: "Help & data", words: "start first steps guide", page: .setup),
            Entry(
                title: "Automatic backup", place: "Backup & restore",
                words: "icloud cloud dropbox google drive save settings new phone encrypt passphrase", page: .backup),
            Entry(
                title: "Restore a backup", place: "Backup & restore",
                words: "import file new phone new pump replacement transfer", page: .backup),
            Entry(title: "Export diagnostics", place: "Help & data", words: "log dexcom", page: .help),
            Entry(
                title: "Export settings and profiles", place: "Help & data",
                words: "pump copy share file basal ratio backup clinic", page: .help),
            Entry(
                title: "Keep the pump’s whole log", place: "Help & data",
                words: "history records raw copy export csv tandem source", page: .help),
            Entry(title: "Version and licences", place: "Help & data", words: "about build fda", page: .help),
            Entry(
                title: "Delete data", place: "Help & data", words: "erase history full reset privacy safety forget",
                page: .deleteData)
        ]
        if AppleWatchSetup.isInThisBuild {
            list.append(
                Entry(
                    title: "Apple Watch", place: "Connected devices",
                    words:
                        "watch remotes screens complications details rows chart ranges passcode wrist dexcom share sensor g7",
                    page: .appleWatch))
        }
        if model.offersControlIQActivities {
            list.append(
                Entry(
                    title: "Start Exercise with a workout", place: "Focus & Shortcuts", words: "apple watch automation",
                    page: .workouts))
        }
        return list
    }

    @MainActor private static func pump(_ model: AppModel) -> [Entry] {
        [
            Entry(
                title: model.offersProfiles ? "Profiles" : "Active profile", place: "Pump",
                words: "profiles personal basal carb ratio correction factor isf target",
                page: .profiles),
            Entry(
                title: "Pump details", place: "Pump",
                words: "pair unpair forget serial api version sync history time", page: .pumpDetails)
        ] + pumpEntries(model).filter(\.offered).map(\.entry)
    }

    /// Every setting kept on the pump, and whether faBolus changes it on this one.
    @MainActor private static func pumpEntries(_ model: AppModel) -> [(offered: Bool, entry: Entry)] {
        var list: [(offered: Bool, entry: Entry)] = []
        func add(_ offered: Bool, _ title: String, _ words: String, _ page: AppPage, place: String = "Pump") {
            list.append((offered, Entry(title: title, place: place, words: words, page: page)))
        }
        add(model.offersControlIQSettings, "Control-IQ", "weight total daily insulin", .controlIQ)
        add(model.offersDeliveryLimits, "Limits", "delivery max bolus basal limit", .limits)
        add(model.offersQuickBolus, "Pump button bolus", "quick bolus", .buttonBolus)
        add(model.offersSleepSchedules, "Sleep schedules", "control-iq", .sleepSchedules)
        add(model.offersTempBasal, "Temp rate", "temporary basal", .tempRate)
        add(
            model.managesInsulin && model.managesCartridge, "Change cartridge",
            "load fill prime tubing cannula infusion set site change reservoir", .cartridge)
        add(
            model.offersPumpAlerts, "Low insulin & reminders",
            "pump reminders auto-off low insulin alert meal site change reservoir after bolus",
            .pumpReminders, place: "Pump › Alerts & sounds")
        add(
            model.offersPumpAlerts, "Pump’s glucose alerts", "cgm alerts high low rising falling no readings",
            .pumpCGMAlerts, place: "Pump › Alerts & sounds")
        add(
            model.offersPumpAlerts, "Pump sounds & snooze", "volume vibrate beep silence", .pumpSounds,
            place: "Pump › Alerts & sounds")
        add(
            model.managesPumpCGM, "CGM sensor", "dexcom g6 g7 pair stop calibrate sensor type transmitter", .cgmSensor)
        return list
    }
}
