import Foundation
import faBolusCore

/// The alert groups a light can show, highest priority first: when several are active, the first one
/// that is switched on colors the lights.
public enum HueAlertGroup: String, Sendable, Hashable, Codable, CaseIterable {
    case lowGlucose
    case pumpAlarm
    case highGlucose
    case pumpSupplies
    case appAlert
    case bedtimeCheck
    case other

    public var label: String {
        switch self {
        case .lowGlucose: "Low glucose"
        case .pumpAlarm: "Pump alarm or malfunction"
        case .highGlucose: "High glucose"
        case .pumpSupplies: "Low pump battery or insulin"
        case .appAlert: "Bolus result or pump disconnected"
        case .bedtimeCheck: "Bedtime check"
        case .other: "Every other alert"
        }
    }

    /// What the group covers, for the settings screen.
    public var detail: String {
        switch self {
        case .lowGlucose:
            "The pump's CGM Fixed low and Low glucose alerts, Control-IQ low, and the backup CGM's urgent low."
        case .pumpAlarm: "Any pump alarm or malfunction, such as an occlusion or an empty cartridge."
        case .highGlucose: "The pump's CGM High glucose alert and Control-IQ high."
        case .pumpSupplies: "The pump's Low power and Low insulin alerts."
        case .appAlert:
            "A bolus whose result is unknown or whose record can't be read, and the pump out of reach for 15 minutes."
        case .bedtimeCheck:
            "Something faBolus's bedtime check found to do before bed, until it's dealt with or morning, "
                + "with or without its notification."
        case .other: "Reminders, every other pump or CGM alert, no CGM data, and a pump link that keeps dropping."
        }
    }

    public var defaultStyle: HueAlertStyle {
        switch self {
        case .lowGlucose: HueAlertStyle(enabled: true, color: .red)
        case .pumpAlarm: HueAlertStyle(enabled: true, color: .magenta)
        case .highGlucose: HueAlertStyle(enabled: true, color: .orange)
        case .pumpSupplies: HueAlertStyle(enabled: true, color: .blue)
        case .appAlert: HueAlertStyle(enabled: true, color: .purple)
        case .bedtimeCheck: HueAlertStyle(enabled: true, color: .yellow)
        case .other: HueAlertStyle(enabled: false, color: .cyan)
        }
    }

    // The pump's notification ids, by kind, as TandemKit's `NotificationBitmap` names them. Only ids it
    // names are grouped; anything else is `.other`.
    static let cgmLowIDs: Set<Int> = [1, 3]  // "Fixed low", "Low glucose"
    static let cgmHighIDs: Set<Int> = [2]  // "High glucose"
    static let controlIQLowID = 51  // alert "Control-IQ low"
    static let controlIQHighID = 50  // alert "Control-IQ high" (`PumpAlertCopyOverlay`)
    static let suppliesAlertIDs: Set<Int> = [0, 17, 2, 3]  // "Low insulin" (0, 17), "Low power" (2, 3)

    /// How long the pump must be out of reach before the lights say so: the app's own default disconnect
    /// delay, so a brief drop the link recovers from doesn't wake anyone. Fixed rather than the phone's
    /// notification setting: the lights don't follow the phone's notifications.
    public static let pumpUnreachableAfter: TimeInterval = 15 * 60

    /// The groups `conditions` light at `now`. The pump's notifications are its last known ones while it is
    /// out of reach: past the pump-status window they're stale and light nothing, so a cleared alert can't
    /// stay lit over "pump out of reach".
    public static func showing(_ conditions: [AlertCondition], freshness: FreshnessThresholds, now: Date) -> Set<
        HueAlertGroup
    > {
        let pumpStale = conditions.contains {
            guard case .pumpUnreachable(let since) = $0 else { return false }
            return !(now.timeIntervalSince(since) < freshness.pumpStatusStaleAfter)
        }
        return Set(
            conditions.compactMap { condition in
                if pumpStale, case .pumpAlert = condition { return nil }
                return classify(condition, now: now)
            })
    }

    /// The group a condition lights at `now`, or `nil` while it doesn't light anything yet.
    public static func classify(_ condition: AlertCondition, now: Date) -> HueAlertGroup? {
        switch condition {
        case .pumpAlert(let alert): return classify(alert)
        case .urgentLowGlucose: return .lowGlucose
        case .bolusResultUnknown, .bolusRecordUnreadable: return .appAlert
        case .pumpUnreachable(let since):
            return now.timeIntervalSince(since) >= pumpUnreachableAfter ? .appAlert : nil
        case .cgmDataLoss, .pumpConnectionUnstable: return .other
        case .bedtimeCheck: return .bedtimeCheck
        }
    }

    static func classify(_ pump: PumpAlert) -> HueAlertGroup {
        if pump.isMalfunction || pump.kind == .alarm { return .pumpAlarm }
        switch pump.kind {
        case .cgmAlert:
            if cgmLowIDs.contains(pump.id) { return .lowGlucose }
            if cgmHighIDs.contains(pump.id) { return .highGlucose }
            return .other
        case .alert:
            if pump.id == controlIQLowID { return .lowGlucose }
            if pump.id == controlIQHighID { return .highGlucose }
            if suppliesAlertIDs.contains(pump.id) { return .pumpSupplies }
            return .other
        case .reminder, .alarm:
            return .other
        }
    }
}
