import Foundation

/// Every consequential pump write a surface can ask for, each tagged with the gate it goes through, so
/// `AccessPolicy` decides every (surface × action) pair and no write exists without a decided gate.
public enum GatedPumpWrite: String, CaseIterable, Sendable {
    // Delivery: the durable ledger, the one-at-a-time and unknown-outcome blocks, then the dose checks.
    case deliverBolus, deliverExtendedBolus

    // Never blocked by a gate: cancelling is a safety stop, and clearing an alert is low-risk. Acknowledging
    // a malfunction stops nothing and starts nothing. Unpairing must stay possible whatever the settings say:
    // the user may be done with the pump.
    case cancelBolus, dismissNotification, acknowledgeMalfunction, unpairOnPump

    // Stopping insulin is a safety stop, like a cancel: never blocked by a gate, but the phone's alone.
    case suspendInsulin

    // The pump managed from the phone: no delivery, but a write the read-only switch stops. The pump's clock
    // follows the phone's on its own, and moves when the pump's records are dated, so it is on the dose path.
    case findMyPump, setPumpClock
    // The Dexcom sensor managed from the phone: its type, its transmitter ID, starting, pairing and stopping a
    // session. The pump's CGM feeds Control-IQ, so it is on the dose path.
    case manageCGMSession
    // A fingerstick sent to the pump's Dexcom as a calibration. Kept apart from the session writes: it starts and
    // stops nothing, but it shifts every later reading the sensor gives, which Control-IQ and the bolus calculator
    // dose from, so it is on the dose path in its own right.
    case calibrateCGM
    // Insulin started again, a cartridge changed, its tubing and cannula filled: each delivers insulin.
    case resumeInsulin, cartridgeAndFill
    // A temp rate set or stopped from the phone: it changes the basal the pump delivers. Stopping one isn't a
    // safety stop the way suspending is (it can raise delivery back to the profile's rate), so the read-only
    // switch stops both; Stop Insulin stays always allowed.
    case setTempBasal, stopTempBasal
    // Control-IQ's Exercise or Sleep started or stopped, and a Control-IQ sleep schedule changed: each changes how
    // Control-IQ doses, so each is on the dose path.
    case setControlIQActivity, editSleepSchedule
    // The personal profiles edited from the phone: a profile created, duplicated, renamed or deleted, a time
    // segment added, changed or deleted, a profile's bolus settings. Editing the active profile's basal changes
    // delivery at once. Activating a profile is kept apart: it changes delivery whatever the profile holds.
    case editProfiles, activateProfile
    // The pump's own alerts, reminders, sounds and snooze set from the phone: one case for all of them, as they
    // carry the same risk. None changes delivery but Auto-Off, which only stops it.
    case editPumpAlerts
    // The pump's delivery limits set from the phone: its max bolus and basal limit. They deliver nothing, but
    // they bound every later bolus and basal rate.
    case editDeliveryLimits
    // Control-IQ's settings from the phone: turning it on or off, the weight and total daily insulin it works
    // from. Turning it on or off changes delivery at once.
    case editControlIQSettings
    // The pump's quick bolus set from the phone: on or off, and the step each press of the pump's button adds,
    // in units or in grams of carbs. It delivers nothing itself, but it turns on a bolus given from the pump's
    // button and sets its size, so it is on the dose path.
    case editQuickBolus
    // Tandem's Mobi app's developer-menu writes (a factory reset, shelf mode, its test-firmware request), from
    // faBolus's Debug menu. Destructive, but no delivery: the read-only switch stops them, and only a DEBUG build
    // that turned them on has the capability.
    case debugPumpWrite

    /// The gate an action goes through.
    public enum Gate: String, Sendable, CaseIterable {
        case ledgeredDelivery
        case alwaysAllowed
        /// A management write from the phone, which the phone's read-only switch stops.
        case pumpManagement
    }

    /// Exhaustive, so a new case can't be added without classifying it.
    public var gate: Gate {
        switch self {
        case .deliverBolus, .deliverExtendedBolus: return .ledgeredDelivery
        case .cancelBolus, .dismissNotification, .acknowledgeMalfunction, .unpairOnPump, .suspendInsulin:
            return .alwaysAllowed
        case .findMyPump, .setPumpClock, .manageCGMSession, .calibrateCGM, .resumeInsulin, .cartridgeAndFill,
            .setTempBasal, .stopTempBasal, .setControlIQActivity, .editSleepSchedule, .editProfiles, .activateProfile,
            .editPumpAlerts, .editDeliveryLimits, .editControlIQSettings, .editQuickBolus, .debugPumpWrite:
            return .pumpManagement
        }
    }

    /// Managing the pump is the phone's alone: no remote offers it, so one asking is refused.
    public var isPhoneOnly: Bool {
        switch self {
        case .deliverBolus, .deliverExtendedBolus, .cancelBolus, .dismissNotification: return false
        case .acknowledgeMalfunction, .unpairOnPump, .findMyPump, .setPumpClock, .manageCGMSession, .calibrateCGM,
            .suspendInsulin, .resumeInsulin, .cartridgeAndFill, .setTempBasal, .stopTempBasal, .setControlIQActivity,
            .editSleepSchedule, .editProfiles, .activateProfile, .editPumpAlerts, .editDeliveryLimits,
            .editControlIQSettings, .editQuickBolus, .debugPumpWrite:
            return true
        }
    }

    /// Whether the connected model's capabilities permit this action. Delivery needs a model that can
    /// take a dose, and an extended bolus also needs the model to offer one (a Mobi; never a t:slim). A
    /// management write needs the model to be one the app manages that way. Cancel and dismiss need nothing.
    public func hasRequiredCapability(in caps: PumpCapabilities) -> Bool {
        switch self {
        case .deliverBolus: return caps.canDeliverBolus
        case .deliverExtendedBolus: return caps.canDeliverBolus && caps.supportsExtendedBolus
        case .cancelBolus, .dismissNotification: return true
        case .acknowledgeMalfunction: return caps.acknowledgesAlertsOnDismiss
        case .unpairOnPump: return caps.managementActions.contains(.unpairOnPump)
        case .findMyPump: return caps.managementActions.contains(.findMyPump)
        case .setPumpClock: return caps.managementActions.contains(.setClock)
        case .manageCGMSession, .calibrateCGM: return caps.managementActions.contains(.cgmSession)
        case .suspendInsulin, .resumeInsulin: return caps.managementActions.contains(.suspendResume)
        case .cartridgeAndFill: return caps.managementActions.contains(.cartridgeChange)
        case .setTempBasal, .stopTempBasal: return caps.managementActions.contains(.tempBasal)
        case .setControlIQActivity: return caps.managementActions.contains(.controlIQActivity)
        case .editSleepSchedule: return caps.managementActions.contains(.sleepSchedule)
        case .editProfiles, .activateProfile: return caps.managementActions.contains(.profiles)
        case .editPumpAlerts: return caps.managementActions.contains(.pumpAlerts)
        case .editDeliveryLimits: return caps.managementActions.contains(.deliveryLimits)
        case .editControlIQSettings: return caps.managementActions.contains(.controlIQSettings)
        case .editQuickBolus: return caps.managementActions.contains(.quickBolus)
        case .debugPumpWrite: return caps.managementActions.contains(.developerWrites)
        }
    }
}
