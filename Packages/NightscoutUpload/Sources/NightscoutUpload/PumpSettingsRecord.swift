import Foundation
import faBolusCore

/// faBolus's own: the pump's settings beyond the profile, in the profile's record so the site keeps each change with its
/// date. Nightscout shows none of it. Times are the pump's own, "HH:MM", and days `mon` to `sun`.
extension NightscoutProfile {
    public struct Settings: Codable, Hashable, Sendable {
        public struct ControlIQ: Codable, Hashable, Sendable {
            public let enabled: Bool
            public let weight: Int?
            /// `lb` or `kg`.
            public let weightUnits: String?
            /// Units.
            public let totalDailyInsulin: Int?
        }
        public struct AutoOff: Codable, Hashable, Sendable {
            public let enabled: Bool
            public let hours: Int
        }
        /// On or off, and for how long or after how long.
        public struct Timed: Codable, Hashable, Sendable {
            public let enabled: Bool
            public let minutes: Int
        }
        public struct Level: Codable, Hashable, Sendable {
            public let enabled: Bool
            public let mgdl: Int
            /// Before it alerts again, 0 for never; for a reminder, how long after.
            public let minutes: Int
        }
        public struct Rate: Codable, Hashable, Sendable {
            public let enabled: Bool
            public let mgdlPerMinute: Int
        }
        public struct GlucoseAlerts: Codable, Hashable, Sendable {
            public var high: Level?
            public var low: Level?
            public var rise: Rate?
            public var fall: Rate?
            /// No reading from the sensor.
            public var outOfRange: Timed?
        }
        public struct Window: Codable, Hashable, Sendable {
            public let enabled: Bool
            public let days: [String]
            public let from: String?
            public let to: String?
        }
        public struct SiteChange: Codable, Hashable, Sendable {
            public let enabled: Bool
            /// Days ahead.
            public let days: Int
            public let at: String?
        }
        public struct Reminders: Codable, Hashable, Sendable {
            public let lowGlucose: Level
            public let highGlucose: Level
            public let afterBolus: Timed
            public let siteChange: SiteChange
            public let mealBolus: [Window]
        }
        public struct QuickBolus: Codable, Hashable, Sendable {
            public let enabled: Bool
            /// `units` or `grams`: which step its button uses.
            public let step: String
            public let units: Double
            public let grams: Double
        }

        /// Units.
        public var maxBolus: Double?
        /// U/h.
        public var maxBasal: Double?
        public var controlIQ: ControlIQ?
        /// The low-insulin alert's level, units.
        public var lowInsulin: Int?
        public var autoOff: AutoOff?
        public var alertSnooze: Timed?
        public var glucoseAlerts: GlucoseAlerts?
        public var sleepSchedules: [Window]?
        public var reminders: Reminders?
        /// By what makes it: `bolus`, `quickBolus`, `alarms`, `alerts`, `reminders`, `cgm`.
        public var sounds: [String: String]?
        public var quickBolus: QuickBolus?

        public init(_ state: PumpState) {
            maxBolus = (state.maxBolusUnits?.value ?? state.bolusCalculator?.value.maxBolusUnits)
                .flatMap(UploadBuilder.amount)
            maxBasal = (state.maxBasalUnitsPerHour?.value).flatMap(UploadBuilder.amount)
            controlIQ = (state.controlIQSettings?.value).map {
                let weighs = $0.weight > 0
                return ControlIQ(
                    enabled: $0.enabled, weight: weighs ? $0.weight : nil,
                    weightUnits: weighs ? ($0.weightUnitRaw == 2 ? "kg" : "lb") : nil,
                    totalDailyInsulin: $0.totalDailyInsulinUnits)
            }
            lowInsulin = state.pumpSettings?.value.lowInsulinThresholdUnits
            autoOff = (state.pumpSettings?.value).map { AutoOff(enabled: $0.autoOffEnabled, hours: $0.autoOffHours) }
            alertSnooze = (state.alertSnooze?.value).map { Timed(enabled: $0.enabled, minutes: $0.minutes) }
            glucoseAlerts = Self.glucoseAlerts(state)
            sleepSchedules = (state.sleepSchedules?.value).map { schedules in
                schedules.map { Self.window($0.enabled, $0.days, $0.startMinutes, $0.endMinutes) }
            }
            reminders = (state.reminders?.value).map(Self.reminders)
            // The two come in replies of their own, and one without the other would look like a change.
            if let pump = state.pumpSounds?.value, let cgm = state.cgmAlertSound?.value {
                var sounds = ["cgm": String(describing: cgm)]
                for category in PumpSoundCategory.allCases {
                    guard let sound = PumpSoundOption(rawValue: pump[category]) else { continue }
                    sounds[category.rawValue] = String(describing: sound)
                }
                self.sounds = sounds
            }
            quickBolus = (state.quickBolus?.value).map {
                QuickBolus(
                    enabled: $0.enabled, step: $0.increment == .grams ? "grams" : "units",
                    units: Double($0.unitsIncrementMilliunits) / 1000,
                    grams: Double($0.carbsIncrementMilligrams) / 1000)
            }
        }

        /// The three come in replies of their own, so nothing is said until all have.
        private static func glucoseAlerts(_ state: PumpState) -> GlucoseAlerts? {
            guard let levels = state.cgmGlucoseAlerts?.value, let rates = state.cgmRateAlerts?.value,
                let range = state.cgmOutOfRangeAlert?.value
            else { return nil }
            func level(_ a: PumpCGMGlucoseAlert) -> Level {
                Level(enabled: a.enabled, mgdl: a.thresholdMgdl, minutes: a.repeatMinutes)
            }
            func rate(_ a: PumpCGMRateAlert) -> Rate { Rate(enabled: a.enabled, mgdlPerMinute: a.mgdlPerMinute) }
            return GlucoseAlerts(
                high: level(levels.high), low: level(levels.low), rise: rate(rates.rise), fall: rate(rates.fall),
                outOfRange: Timed(enabled: range.enabled, minutes: range.minutes))
        }

        private static func reminders(_ r: PumpReminders) -> Reminders {
            Reminders(
                lowGlucose: Level(
                    enabled: r.lowGlucose.enabled, mgdl: r.lowGlucoseMgdl, minutes: r.lowGlucose.frequency),
                highGlucose: Level(
                    enabled: r.highGlucose.enabled, mgdl: r.highGlucoseMgdl, minutes: r.highGlucose.frequency),
                afterBolus: Timed(enabled: r.afterBolus.enabled, minutes: r.afterBolus.frequency),
                siteChange: SiteChange(
                    enabled: r.siteChange.enabled, days: r.siteChangeDays, at: time(r.siteChange.frequency)),
                mealBolus: r.mealBolus.map { window($0.enabled, $0.days, $0.startMinute, $0.endMinute) })
        }

        private static func window(_ enabled: Bool, _ days: Int, _ start: Int, _ end: Int) -> Window {
            let names = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
            return Window(
                enabled: enabled, days: names.enumerated().filter { days & (1 << $0.offset) != 0 }.map(\.element),
                from: time(start), to: time(end))
        }

        /// `nil` for one never set, which the pump holds as a number past the day.
        private static func time(_ minute: Int) -> String? {
            (0..<1440).contains(minute) ? String(format: "%02d:%02d", minute / 60, minute % 60) : nil
        }

        /// The pump's settings are read one by one after a launch, some of them once a day. What hasn't been read yet
        /// is as it was last sent, or each launch would add profiles to the site.
        func filling(from sent: Settings?) -> Settings {
            guard let sent else { return self }
            var whole = self
            whole.maxBolus = maxBolus ?? sent.maxBolus
            whole.maxBasal = maxBasal ?? sent.maxBasal
            whole.controlIQ = controlIQ ?? sent.controlIQ
            whole.lowInsulin = lowInsulin ?? sent.lowInsulin
            whole.autoOff = autoOff ?? sent.autoOff
            whole.alertSnooze = alertSnooze ?? sent.alertSnooze
            whole.glucoseAlerts = glucoseAlerts ?? sent.glucoseAlerts
            whole.sleepSchedules = sleepSchedules ?? sent.sleepSchedules
            whole.reminders = reminders ?? sent.reminders
            whole.sounds = sounds ?? sent.sounds
            whole.quickBolus = quickBolus ?? sent.quickBolus
            return whole
        }

        var isEmpty: Bool { maxBolus == nil && maxBasal == nil && controlIQ == nil && more == nil }

        /// All but the first three, which were sent before the rest, as text that changes when any of it does; `nil` for
        /// none of it.
        var more: String? {
            var rest = self
            rest.maxBolus = nil
            rest.maxBasal = nil
            rest.controlIQ = nil
            guard let data = try? UploadItem.encoder.encode(rest), data != Data("{}".utf8) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
