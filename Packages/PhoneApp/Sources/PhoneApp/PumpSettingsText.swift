import Foundation
import NightscoutUpload
import faBolusCore

/// The pump's settings and profiles as a text file to keep or hand to a clinic, each group with when the pump last said
/// so. What hasn't been read is named at the end, so a value missing isn't taken for one that is off.
enum PumpSettingsText {
    static func text(_ pump: PumpState, now: Date, timeZone: TimeZone = .current) -> String {
        let stamp = Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: timeZone).year().month().day()
            .time(includingFractionalSeconds: false)
        func time(_ date: Date) -> String { String(date.formatted(stamp).dropLast(3)) }
        var out = ["Pump settings, exported from faBolus \(time(now))"]
        if !pump.model.displayName.isEmpty { out.append("Pump: \(pump.model.displayName)") }
        var missing: [String] = []
        func group(_ title: String, _ read: [Date?], _ lines: [String]?) {
            guard let lines, !lines.isEmpty, let oldest = read.compactMap({ $0 }).min() else {
                missing.append(title)
                return
            }
            out += ["", "\(title) (read \(time(oldest)))"] + lines.map { "  \($0)" }
        }
        profiles(pump, group)
        settings(pump, group)
        if !missing.isEmpty {
            out += ["", "Not read from the pump, which isn't the same as off:"] + missing.map { "  \($0)" }
        }
        return out.joined(separator: "\n") + "\n"
    }

    private typealias Group = (_ title: String, _ read: [Date?], _ lines: [String]?) -> Void

    private static func profiles(_ pump: PumpState, _ group: Group) {
        let active = pump.profile
        if let active {
            let p = active.value
            group(
                "Profile \(name(p.name)), in use", [active.receivedAt],
                profile(p.insulinDurationMinutes, p.carbEntryEnabled, p.segments))
        } else {
            group("Profile in use", [], nil)
        }
        guard let all = pump.personalProfiles else { return group("Other profiles", [], nil) }
        // By the pump's ID: the list may be older than a change of the active one.
        for p in all.value where active.map({ $0.value.profileID != p.profileID }) ?? true {
            group(
                "Profile \(name(p.name))", [all.receivedAt],
                profile(p.insulinDurationMinutes, p.carbEntryEnabled, p.segments))
        }
    }

    private static func name(_ name: String) -> String { name.isEmpty ? "with no name" : "\"\(name)\"" }

    private static func profile(
        _ duration: Int, _ carbs: Bool, _ segments: [InsulinDeliveryProfile.Segment]
    ) -> [String] {
        ["Insulin duration: \(number(Double(duration) / 60)) hours", "Carbs: \(carbs ? "on" : "off")"]
            + segments.sorted { $0.startMinute < $1.startMinute }.map { s in
                let parts = [
                    "basal \(s.basalUnitsPerHour.map { "\(number($0)) U/h" } ?? "not set")",
                    "carb ratio \(s.carbRatio.map { "1 U to \(number($0)) g" } ?? "not set")",
                    "correction factor \(s.insulinSensitivity.map { "1 U to \($0) mg/dL" } ?? "not set")",
                    "target \(s.targetMgdl.map { "\($0) mg/dL" } ?? "not set")"
                ]
                return "From \(clock(s.startMinute)): " + parts.joined(separator: ", ")
            }
    }

    private static func settings(_ pump: PumpState, _ group: Group) {
        let s = NightscoutProfile.Settings(pump)
        // Two replies, so one can be there without the other.
        let limits = [
            "Maximum bolus: \(s.maxBolus.map { "\(number($0)) U" } ?? "not read")",
            "Maximum basal: \(s.maxBasal.map { "\(number($0)) U/h" } ?? "not read")"
        ]
        group(
            "Limits",
            [
                pump.maxBolusUnits?.receivedAt ?? pump.bolusCalculator?.receivedAt,
                pump.maxBasalUnitsPerHour?.receivedAt
            ], s.maxBolus == nil && s.maxBasal == nil ? nil : limits)
        group(
            "Control-IQ", [pump.controlIQSettings?.receivedAt],
            s.controlIQ.map { iq in
                [
                    "Control-IQ: \(onOff(iq.enabled))",
                    iq.weight.map { "Weight: \($0) \(iq.weightUnits ?? "")" },
                    iq.totalDailyInsulin.map { "Total daily insulin: \($0) U" }
                ].compactMap { $0 }
            })
        group(
            "Sleep schedules", [pump.sleepSchedules?.receivedAt],
            s.sleepSchedules.map { $0.isEmpty ? ["None"] : numbered("Schedule", $0) })
        group(
            "Low insulin and Auto-Off", [pump.pumpSettings?.receivedAt],
            pump.pumpSettings.map { _ in
                [
                    s.lowInsulin.map { "Low-insulin alert at: \($0) U" },
                    s.autoOff.map { "Auto-Off: \(onOff($0.enabled)), after \($0.hours) hours" }
                ].compactMap { $0 }
            })
        group(
            "Glucose alerts",
            [pump.cgmGlucoseAlerts?.receivedAt, pump.cgmRateAlerts?.receivedAt, pump.cgmOutOfRangeAlert?.receivedAt],
            s.glucoseAlerts.map(glucoseAlerts))
        group("Reminders", [pump.reminders?.receivedAt], s.reminders.map(reminders))
        group(
            "Alert snooze", [pump.alertSnooze?.receivedAt],
            s.alertSnooze.map { ["Snooze: \(onOff($0.enabled)), \($0.minutes) minutes"] })
        let sounds = [
            ("bolus", "Bolus"), ("quickBolus", "Button bolus"), ("alarms", "Alarms"), ("alerts", "Alerts"),
            ("reminders", "Reminders"), ("cgm", "CGM alerts")
        ]
        group(
            "Sounds", [pump.pumpSounds?.receivedAt, pump.cgmAlertSound?.receivedAt],
            s.sounds.map { said in
                sounds.compactMap { key, title in said[key].map { "\(title): \(words($0))" } }
            })
        group(
            "Button bolus", [pump.quickBolus?.receivedAt],
            s.quickBolus.map {
                [
                    "Button bolus: \(onOff($0.enabled))",
                    "Each press: \($0.step == "grams" ? "\(number($0.grams)) g" : "\(number($0.units)) U")"
                ]
            })
    }

    private static func glucoseAlerts(_ a: NightscoutProfile.Settings.GlucoseAlerts) -> [String] {
        func level(_ title: String, _ l: NightscoutProfile.Settings.Level?) -> String? {
            l.map {
                "\(title): \(onOff($0.enabled)), \($0.mgdl) mg/dL, "
                    + ($0.minutes == 0 ? "not repeated" : "again after \($0.minutes) minutes")
            }
        }
        func rate(_ title: String, _ r: NightscoutProfile.Settings.Rate?) -> String? {
            r.map { "\(title): \(onOff($0.enabled)), \($0.mgdlPerMinute) mg/dL a minute" }
        }
        return [
            level("High", a.high), level("Low", a.low), rate("Rise", a.rise), rate("Fall", a.fall),
            a.outOfRange.map { "No readings: \(onOff($0.enabled)), after \($0.minutes) minutes" }
        ].compactMap { $0 }
    }

    private static func reminders(_ r: NightscoutProfile.Settings.Reminders) -> [String] {
        [
            "Low glucose: \(onOff(r.lowGlucose.enabled)), below \(r.lowGlucose.mgdl) mg/dL, "
                + "after \(r.lowGlucose.minutes) minutes",
            "High glucose: \(onOff(r.highGlucose.enabled)), above \(r.highGlucose.mgdl) mg/dL, "
                + "after \(r.highGlucose.minutes) minutes",
            "After a bolus: \(onOff(r.afterBolus.enabled)), after \(r.afterBolus.minutes) minutes",
            "Site change: \(onOff(r.siteChange.enabled)), after \(r.siteChange.days) days"
                + (r.siteChange.at.map { " at \($0)" } ?? "")
        ] + numbered("Meal bolus", r.mealBolus)
    }

    private static func numbered(_ title: String, _ windows: [NightscoutProfile.Settings.Window]) -> [String] {
        windows.enumerated().map { i, w in
            let days = w.days.map(\.capitalized).joined(separator: " ")
            let hours = w.from.flatMap { from in w.to.map { "\(from) to \($0)" } }
            return "\(title) \(i + 1): "
                + [onOff(w.enabled), days.isEmpty ? nil : days, hours].compactMap { $0 }.joined(separator: ", ")
        }
    }

    private static func onOff(_ on: Bool) -> String { on ? "on" : "off" }

    /// `mediumBeep` as "medium beep".
    private static func words(_ name: String) -> String {
        name.reduce(into: "") { $0 += $1.isUppercase ? " \($1.lowercased())" : String($1) }
    }

    /// The same whatever the phone's language, for a program to read too.
    private static func number(_ value: Double) -> String {
        value.formatted(
            .number.precision(.fractionLength(0...3)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    private static func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
}
