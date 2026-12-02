import Foundation
import faBolusCore

/// One of the app's showing notifications, as the lights see it: its category and, for a mirrored pump
/// notification, the pump's own alert. The phone builds these from the alerts it shows in the app and the
/// watch mirrors, so a category the user turned off on the phone doesn't light a bulb either.
public struct HueAlertInput: Sendable, Hashable {
    public var category: NotificationBroker.Category
    public var pumpAlert: PumpAlert?

    public init(category: NotificationBroker.Category, pumpAlert: PumpAlert?) {
        self.category = category
        self.pumpAlert = pumpAlert
    }
}

/// The alert groups a light can show, highest priority first: when several are active, the first one
/// that is switched on colors the lights.
public enum HueAlertGroup: String, Sendable, Hashable, Codable, CaseIterable {
    case lowGlucose
    case pumpAlarm
    case highGlucose
    case pumpSupplies
    case appAlert
    case other

    public var label: String {
        switch self {
        case .lowGlucose: "Low glucose"
        case .pumpAlarm: "Pump alarm or malfunction"
        case .highGlucose: "High glucose"
        case .pumpSupplies: "Low pump battery or insulin"
        case .appAlert: "Bolus result or pump disconnected"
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
        case .appAlert: "A bolus whose result is unknown, and the pump out of reach."
        case .other: "Reminders and every pump, CGM or app alert not listed above."
        }
    }

    public var defaultStyle: HueAlertStyle {
        switch self {
        case .lowGlucose: HueAlertStyle(enabled: true, color: .red)
        case .pumpAlarm: HueAlertStyle(enabled: true, color: .magenta)
        case .highGlucose: HueAlertStyle(enabled: true, color: .orange)
        case .pumpSupplies: HueAlertStyle(enabled: true, color: .blue)
        case .appAlert: HueAlertStyle(enabled: true, color: .purple)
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

    /// The group an alert belongs to.
    public static func classify(_ alert: HueAlertInput) -> HueAlertGroup {
        switch alert.category {
        case .urgentLowGlucose: return .lowGlucose
        case .bolusReconciliation, .pumpDisconnect: return .appAlert
        case .pumpConnectionUnstable, .cgmDataLoss, .bolusDeliveryFailed, .remoteBolusRejected: return .other
        case .pumpAlert, .pumpCgmAlert:
            guard let pump = alert.pumpAlert else { return .other }
            return classify(pump)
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
