import Foundation
import GlucoseSources
import HueLights
import NightscoutUpload
import faBolusCore

/// The app's settings as a backup keeps them. Nothing here signs in to anything: what has to be paired or signed in to
/// again is only named (`Connection`).
public struct AppSettingsBackup: Codable, Hashable, Sendable {
    /// `AppSettings`' values by their storage key; null for one that is unset.
    public var settings: [String: JSONValue]
    public var alerts: AlertPolicy
    /// The lights' colors and modes, without the bridge or its lights.
    public var hue: HueSettings
    /// The backup CGM chosen, by its id, without its account or transmitter.
    public var backupCGM: String?
    /// What was being sent to Nightscout, by name. Told, never turned on: the site is connected again first.
    public var nightscout: [String]
    /// The Macs allowed to bolus, each by a fingerprint of its pairing.
    public var macsMayBolus: [String]
    public var connections: [Connection]

    /// Something the user sets up again by hand, because a backup holds no key, password or pairing.
    public enum Connection: String, Codable, Sendable, CaseIterable {
        case pump, mac, hue, nightscout, dexcomShare, transmitterID

        public var again: String {
            switch self {
            case .pump: return "Pair your pump"
            case .mac: return "Pair your Mac"
            case .hue: return "Pair the Hue bridge and choose its lights"
            case .nightscout: return "Connect to Nightscout and choose what is sent"
            case .dexcomShare: return "Sign in to Dexcom Share"
            case .transmitterID: return "Enter your G6 transmitter ID"
            }
        }
    }
}

/// What a backup does with each of `AppSettings`' stored values.
@MainActor
enum BackupRule {
    /// Saved and restored.
    case saved(Place, Field)
    /// Saved and restored, and named one by one before it is: it decides who may change the pump or dose, or answers a
    /// question for the user.
    case permission(String, Field)
    /// The Macs' permission to bolus, which belongs to a pairing and not to this phone's list (`macsMayBolus`).
    case macs
    /// This phone's own: what it has shown, what is on for now, or what other files it goes with.
    case left

    /// Where in Settings it is, for the list of what a restore changes.
    enum Place: String, CaseIterable {
        case bolus = "Bolus entry"
        case display = "Display and chart"
        case oldReadings = "Old readings"
        case watch = "Watch"
        case appleWatch = "Apple Watch"
        case liveActivity = "Live Activity"
        case alerts = "Alerts and bedtime check"
    }

    struct Field {
        let read: (AppSettings) -> JSONValue?
        /// False when the value isn't one of the setting's type.
        let write: (AppSettings, JSONValue) -> Bool
        let words: (JSONValue) -> String
    }

    static func field<Value: Codable>(
        _ path: ReferenceWritableKeyPath<AppSettings, Value>, words: @escaping (Value) -> String = { "\($0)" }
    ) -> Field {
        Field(
            read: { try? JSONValue($0[keyPath: path]) },
            write: { settings, json in
                guard let value = try? json.whole(Value.self) else { return false }
                settings[keyPath: path] = value
                return true
            }, words: { json in (try? json.whole(Value.self)).map(words) ?? "" })
    }

    static func toggle(_ path: ReferenceWritableKeyPath<AppSettings, Bool>) -> Field {
        field(path) { $0 ? "On" : "Off" }
    }
}

extension AppSettings.Key {
    /// Exhaustive, so a setting can't be added without deciding what a backup does with it.
    @MainActor var backup: BackupRule {
        typealias Rule = BackupRule
        switch self {
        case .defaultBolusMode: return .saved(.bolus, Rule.field(\.defaultBolusMode))
        case .bolusIncrement: return .saved(.bolus, Rule.field(\.bolusIncrement))
        case .carbIncrement: return .saved(.bolus, Rule.field(\.carbIncrement))
        case .showBolusReasoning: return .saved(.bolus, Rule.toggle(\.showBolusReasoning))
        case .missedMealPrefill: return .saved(.bolus, Rule.toggle(\.missedMealPrefill))
        case .tiaMode: return .saved(.bolus, Rule.toggle(\.tiaMode))
        case .tiaModeRounding: return .saved(.bolus, Rule.field(\.tiaModeRounding))
        case .autoAcceptCorrection:
            return .permission("Choose the corrected dose for me", Rule.toggle(\.autoAcceptCorrection))

        case .glucoseUnit: return .saved(.display, Rule.field(\.glucoseUnit))
        case .showGlucoseUnitLabels: return .saved(.display, Rule.toggle(\.showGlucoseUnitLabels))
        case .showGlucoseAxis: return .saved(.display, Rule.toggle(\.showGlucoseAxis))
        case .showIOBAxis: return .saved(.display, Rule.toggle(\.showIOBAxis))
        case .showBolusBars: return .saved(.display, Rule.toggle(\.showBolusBars))
        case .showBasal: return .saved(.display, Rule.toggle(\.showBasal))
        case .glucosePlotFloor: return .saved(.display, Rule.field(\.glucosePlotFloor))
        case .glucosePlotCeiling: return .saved(.display, Rule.field(\.glucosePlotCeiling))
        case .glucosePlotStyle: return .saved(.display, Rule.field(\.glucosePlotStyle))
        case .showStats: return .saved(.display, Rule.toggle(\.showStats))
        case .detailsOrder: return .saved(.display, Rule.field(\.detailsOrder))
        case .detailsOpen: return .saved(.display, Rule.toggle(\.detailsOpen))
        case .pillsOrder: return .saved(.display, Rule.field(\.pillsOrder))
        case .showPumpCGMAlertLimits: return .saved(.display, Rule.toggle(\.showPumpCGMAlertLimits))

        case .glucoseStaleMinutes: return .saved(.oldReadings, Rule.field(\.glucoseStaleMinutes))
        case .glucoseHideDelayMinutes: return .saved(.oldReadings, Rule.field(\.glucoseHideDelayMinutes))
        case .pumpStatusStaleMinutes: return .saved(.oldReadings, Rule.field(\.pumpStatusStaleMinutes))

        case .phoneReadOnly: return .permission("View only on this iPhone", Rule.toggle(\.phoneReadOnly))
        case .remotesReadOnly: return .permission("View only on other devices", Rule.toggle(\.remotesReadOnly))
        case .garminBolusEnabled: return .permission("Bolus from the watch", Rule.toggle(\.garminBolusEnabled))
        case .appleWatchBolusEnabled:
            return .permission("Bolus from the Apple Watch", Rule.toggle(\.appleWatchBolusEnabled))
        case .appleWatchChecksWearer:
            return .permission("Ask for the passcode on the Apple Watch", Rule.toggle(\.appleWatchChecksWearer))
        case .liveActivityBolusEnabled:
            return .permission("Bolus from the Lock Screen", Rule.toggle(\.liveActivityBolusEnabled))
        case .remoteBolusLimitUnits:
            return .permission(
                "Largest bolus from other devices",
                Rule.field(\.remoteBolusLimitUnits) { $0.map { formatUnits($0) } ?? "No limit" })
        case .controlIQFollowsFocus:
            return .permission("Focus and Shortcuts set Exercise and Sleep", Rule.toggle(\.controlIQFollowsFocus))
        case .pumpSoundsFollowFocus:
            return .permission("Focus and Shortcuts set the pump’s sounds", Rule.toggle(\.pumpSoundsFollowFocus))
        case .macsMayBolus: return .macs

        case .watchPlotFloor: return .saved(.watch, Rule.field(\.watchPlotFloor))
        case .watchPlotCeiling: return .saved(.watch, Rule.field(\.watchPlotCeiling))
        case .muteWatchOneWayNotice: return .saved(.watch, Rule.toggle(\.muteWatchOneWayNotice))
        case .watchDefaultBolusMode: return .saved(.watch, Rule.field(\.watchDefaultBolusMode))
        case .watchScreenOrder: return .saved(.watch, Rule.field(\.watchScreenOrder))
        case .watchDefaultScreen: return .saved(.watch, Rule.field(\.watchDefaultScreen))
        case .watchDetailsOrder: return .saved(.watch, Rule.field(\.watchDetailsOrder))
        case .watchClock: return .saved(.watch, Rule.field(\.watchClock))
        case .watchClockAfterBolus: return .saved(.watch, Rule.toggle(\.watchClockAfterBolus))
        case .watchChartRanges: return .saved(.watch, Rule.field(\.watchChartRanges))
        case .complicationSlots: return .saved(.watch, Rule.field(\.complicationSlots))
        case .complicationNames: return .saved(.watch, Rule.toggle(\.complicationNames))

        case .appleWatchLayout: return .saved(.appleWatch, Rule.field(\.appleWatchLayout))
        // It lends this phone's Dexcom Share sign-in, which isn't in a backup, and counts what the watch was told.
        case .appleWatchDexcom: return .left

        case .liveActivityEnabled: return .saved(.liveActivity, Rule.toggle(\.liveActivityEnabled))
        case .liveActivityLayout: return .saved(.liveActivity, Rule.field(\.liveActivityLayout))

        case .bedtimeCheck: return .saved(.alerts, Rule.field(\.bedtimeCheck))
        case .quietFollowsFocus: return .saved(.alerts, Rule.toggle(\.quietFollowsFocus))

        // On for now, by hand: a backup months old must not quiet a phone.
        case .quietNow, .quietUntil: return .left
        // They go with the copy of the log, which isn't in a backup.
        case .keepsPumpLog, .pumpLogHasGap: return .left
        // What this phone has shown its user.
        case .hasCompletedOnboarding, .notificationDisclosureShown, .screenlessNoteShown, .setupStepsShown: return .left
        // From when there was one Mac.
        case .macBolusEnabled: return .left
        }
    }
}

extension AppSettings {
    /// The settings a backup keeps, by storage key.
    func backupValues() -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for key in Key.allCases {
            switch key.backup {
            case .saved(_, let field), .permission(_, let field): values[key.rawValue] = field.read(self)
            case .macs, .left: break
            }
        }
        return values
    }

    /// Sets every one of `values`. False, with some of them perhaps set, when one has no setting or isn't of its type: try
    /// it on `trial` first.
    private func set(_ values: [String: JSONValue]) -> Bool {
        for (name, value) in values {
            switch Key(rawValue: name)?.backup {
            case .saved(_, let field), .permission(_, let field):
                // One the same is left alone: setting it would tell everything that follows it.
                guard field.read(self) == value || field.write(self, value) else { return false }
            case .macs, .left, nil: return false
            }
        }
        return true
    }

    /// `values` as they are after a relaunch: set on settings of their own and read again, so every rule the app has for a
    /// stored value is asked. Nil when one has no setting or isn't of its type.
    private static func relaunched(with values: [String: JSONValue]) -> [String: JSONValue]? {
        let store = MemoryDefaults()
        guard AppSettings(defaults: store).set(values) else { return nil }
        return AppSettings(defaults: store).backupValues()
    }

    /// The settings a backup is made of. As a relaunch would have them, since a file with a value it wouldn't keep is
    /// refused (`accepts`), and a backup must open.
    func settledBackupValues() -> [String: JSONValue] {
        let values = backupValues()
        return Self.relaunched(with: values) ?? values
    }

    /// Whether `values` are all settings this app has, with values it would keep.
    static func accepts(_ values: [String: JSONValue]) -> Bool {
        guard let after = relaunched(with: values) else { return false }
        return values.allSatisfy { name, value in after[name].map(value.isKept(in:)) ?? false }
    }

    /// Restores `values`, all or none.
    func restore(_ values: [String: JSONValue]) -> Bool { Self.accepts(values) && set(values) }
}

/// Settings kept in memory and nowhere else, to try a backup's on.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func object(forKey name: String) -> Any? { values[name] }
    override func set(_ value: Any?, forKey name: String) { values[name] = value }
    override func set(_ value: Bool, forKey name: String) { values[name] = value }
    override func set(_ value: Int, forKey name: String) { values[name] = value }
    override func set(_ value: Double, forKey name: String) { values[name] = value }
    override func removeObject(forKey name: String) { values[name] = nil }
}
