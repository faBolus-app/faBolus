import Alerts
import Foundation
import faBolusCore

// MARK: - The bedtime check

extension AppModel {
    static let bedtimePlannerKey = "bedtimeCheck.planner"

    static func loadBedtimePlanner(_ defaults: UserDefaults) -> BedtimePlanner {
        defaults.data(forKey: bedtimePlannerKey).flatMap { try? JSONDecoder().decode(BedtimePlanner.self, from: $0) }
            ?? BedtimePlanner()
    }

    /// The bedtime settings in effect now: the wake time from tonight's Control-IQ Sleep schedule when it
    /// follows one.
    public var bedtimeSettings: BedtimeCheckSettings {
        settings.bedtimeCheck.resolved(
            sleepSchedules: pump.sleepSchedules?.value, now: now, calendar: BedtimeWording().calendar)
    }

    /// The Sleep schedule the wake time follows tonight, if any.
    public var followedSleepSchedule: ControlIQSleepSchedule? {
        settings.bedtimeCheck.followedSchedule(
            pump.sleepSchedules?.value, now: now, calendar: BedtimeWording().calendar)
    }

    /// Feeds the bedtime planner one event and hands the alert pipeline its notice when it changed, in order.
    /// Read only toward the pump: it reads the session's state and the history store, and sends nothing.
    func bedtimeEvent(_ event: BedtimePlanner.Event) {
        let saved = bedtimePlanner
        let before = bedtimePlanner.notice
        let now = now
        bedtimePlanner.handle(event, settings: bedtimeSettings, now: now, wording: BedtimeWording(pump: pumpWording)) {
            wake, _ in
            bedtimeReport(now: now, wake: wake)
        }
        if bedtimePlanner != saved, let data = try? JSONEncoder().encode(bedtimePlanner) {
            environment.settingsDefaults.set(data, forKey: Self.bedtimePlannerKey)
        }
        guard bedtimePlanner.notice != before || !bedtimeToldAlerts else { return }
        bedtimeToldAlerts = true
        let notice = bedtimePlanner.notice
        toAlerts.send { [alerts] in await alerts.bedtimeNoticeChanged(notice) }
    }

    /// What the check would find now, for a night ending at `wake` (the next wake time when `nil`).
    public func bedtimeReport(now: Date? = nil, wake: Date? = nil) -> BedtimeReport {
        let now = now ?? self.now
        let settings = bedtimeSettings
        let wake =
            wake ?? BedtimePlanner.next(settings.wakeMinutes, after: now, calendar: BedtimeWording().calendar)
        let window = BedtimeCheck.historyWindow(now: now, wake: wake)
        let key = Int((window.lowerBound.timeIntervalSince1970 / 900).rounded(.down))
        if bedtimeHistory.map({ $0.key != key || $0.wake != wake }) ?? true {
            bedtimeHistory = (
                key, wake, historyStore?.deliveryChanges(in: window) ?? [], historyStore?.boluses(in: window) ?? []
            )
        }
        let inputs = BedtimeCheckInputs(
            pump: pump, deliveryChanges: bedtimeHistory?.changes ?? [], boluses: bedtimeHistory?.boluses ?? [],
            batteryLog: batteryLog, freshness: freshness)
        return BedtimeCheck.report(inputs, settings: settings, now: now, wake: wake)
    }

    /// Records a battery reading for the bedtime check's drain, saved with the settings.
    func recordBattery(_ reading: Observed<PumpBattery>) {
        let next = BatterySample.adding(reading, to: batteryLog)
        guard next != batteryLog else { return }
        batteryLog = next
        if let data = try? JSONEncoder().encode(next) {
            environment.settingsDefaults.set(data, forKey: Self.batteryLogKey)
        }
    }

    static let batteryLogKey = "bedtimeCheck.batteryLog"

    static func loadBatteryLog(_ defaults: UserDefaults) -> [BatterySample] {
        defaults.data(forKey: batteryLogKey).flatMap { try? JSONDecoder().decode([BatterySample].self, from: $0) } ?? []
    }

    /// A pump reading changed: a Control-IQ activity is an edge to look at, and every change is a tick.
    func bedtimeReadingsChanged(_ changed: Set<PumpState.Reading>, _ state: PumpState) {
        if changed.contains(.battery), let battery = state.battery { recordBattery(battery) }
        guard launched else { return }
        if changed.contains(.controlIQ), let controlIQ = state.controlIQ {
            bedtimeEvent(.controlIQ(controlIQ.value.activity, at: controlIQ.agedFrom))
        }
        bedtimeEvent(.tick)
    }
}
