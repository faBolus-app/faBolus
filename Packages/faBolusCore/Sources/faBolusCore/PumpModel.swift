import Foundation

/// Which pump the app is talking to.
///
/// The model comes from the advertised name prefix (pumpx2 reads it with the Device Information
/// Service), never from the API version: a t:slim X2 reports API 4.0, so a version table can't tell a
/// t:slim from a Mobi.
public enum PumpModel: String, Sendable, Hashable, Codable, CaseIterable {
    case tslimX2, mobi, unknown

    /// The model named by a pump's advertised Bluetooth name, using pumpx2's prefixes. Anything else is
    /// `.unknown`, and an unknown pump never delivers.
    public init(advertisedName: String) {
        if advertisedName.hasPrefix("tslim X2") {
            self = .tslimX2
        } else if advertisedName.hasPrefix("Tandem Mobi") {
            self = .mobi
        } else {
            self = .unknown
        }
    }

    /// User-facing model name. Empty for `.unknown`, so nothing is shown before the model is known.
    public var displayName: String {
        switch self {
        case .tslimX2: return "t:slim X2"
        case .mobi: return "Mobi"
        case .unknown: return ""
        }
    }

    /// Manufacturer legal name, kept here so a future non-Tandem model overrides it in one place.
    public var manufacturer: String { "Tandem Diabetes Care" }

    /// What the app does with this model before its API version is known: when choosing a pump to pair
    /// with, or reconnecting to a stored pairing. Read forms and anything else that needs the version
    /// come from `PumpCapabilities.derive` once the pump has said it.
    public var capabilities: PumpCapabilities {
        PumpCapabilities.derive(model: self, apiVersion: nil, features: [])
    }
}

/// The models this build connects to and delivers to. Kept apart from what each model can do, so turning
/// a model on is one change here, and every gate that asks the capability value follows it.
public struct PumpSupport: Sendable, Hashable, Codable {
    /// The models this build pairs with and connects to.
    public var connects: Set<PumpModel>
    /// The models this build may deliver a bolus to. Never wider than `connects`.
    public var delivers: Set<PumpModel>
    /// The models a remote (the watch, the Live Activity) may bolus in this build. Never wider than
    /// `delivers`, so a model a remote may bolus still takes no dose until the build delivers to it.
    public var remoteDelivers: Set<PumpModel>
    /// A watch holds the pump, and this phone reads it through the watch: nothing that changes insulin or the pump's
    /// settings goes that way. Never saved with the value.
    public var isThroughWatch = false

    public init(connects: Set<PumpModel>, delivers: Set<PumpModel>, remoteDelivers: Set<PumpModel> = [.tslimX2]) {
        self.connects = connects
        self.delivers = delivers.intersection(connects)
        self.remoteDelivers = remoteDelivers.intersection(self.delivers)
    }

    #if DEBUG
    /// DEBUG builds only, off by default: the Debug menu's own API window for a Mobi, for connecting and
    /// delivering alike, as Tandem's developer menu offers one. Never saved with the value.
    public var mobiAPIWindowOverride: MobiAPIWindowOverride?
    /// DEBUG builds only, off by default: the Debug menu may send Tandem's Mobi app's developer-menu writes. The
    /// one place both TandemKit's switch for them and faBolus's capability (`PumpManagementAction.developerWrites`)
    /// are taken from. Never saved with the value.
    public var allowsDeveloperWrites = false
    #endif

    /// The API versions a Mobi is connected to and delivered to: Tandem's window, or in a DEBUG build the Debug
    /// menu's override of it; nil for no limit.
    public var mobiAPIWindow: Range<PumpAPIVersion>? {
        #if DEBUG
        if let mobiAPIWindowOverride { return mobiAPIWindowOverride.window }
        #endif
        return PumpCapabilities.mobiAPIWindow
    }

    private enum CodingKeys: String, CodingKey { case connects, delivers, remoteDelivers }

    /// Decoded through the initializer, so `delivers` is never wider than `connects`, nor `remoteDelivers`
    /// than `delivers`. A value saved before remotes were kept apart takes the default.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let connects = try c.decode(Set<PumpModel>.self, forKey: .connects)
        let delivers = try c.decode(Set<PumpModel>.self, forKey: .delivers)
        if let remote = try c.decodeIfPresent(Set<PumpModel>.self, forKey: .remoteDelivers) {
            self.init(connects: connects, delivers: delivers, remoteDelivers: remote)
        } else {
            self.init(connects: connects, delivers: delivers)
        }
    }

    /// This build: a t:slim X2 and a Mobi, each connected to and delivered to (the owner's decision, 2026-12-16,
    /// taken before the Mobi's saline bench), from the phone and from the remotes: a Mobi's watch flow (its
    /// words, its CGM caution, the extended bolus, clearing an unknown outcome from the watch) is built.
    public static let thisBuild = PumpSupport(
        connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi], remoteDelivers: [.tslimX2, .mobi])

    /// The names of the models this build delivers to, for the words that name the paired pump.
    public var deliverableNames: String {
        PumpModel.allCases.filter(delivers.contains).map(\.displayName).joined(separator: " or ")
    }
}

/// Feature bits the pump reports (PumpFeatures), as far as the app decides anything from them.
public struct PumpFeatures: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Dynamic CGM warm-up (the secondary features' bit 9). Tandem's Mobi app reads CGM status C, not B,
    /// when it is set.
    public static let dynamicCGMWarmUp = PumpFeatures(rawValue: 1 << 0)
}

/// A pairing code's shape. The scheme follows from the code the pump shows.
public enum PairingCodeKind: String, Sendable, Hashable, CaseIterable {
    /// 16 characters, older t:slim firmware's legacy pairing.
    case legacy16
    /// 6 digits, J-PAKE.
    case jpake6
}

/// Where the user acts on the pump when the app's words send them there.
public enum PumpControls: Sendable, Hashable {
    /// Its own screen and buttons: the user can check, clear and cancel there.
    case ownScreen
    /// No screen of its own: the phone is its display, so the app must show every state and setting.
    case phoneIsDisplay
    /// Not identified yet. Nothing is offered, and the words name the pump generically.
    case unidentified
}

/// The form of LastBolusStatus the app asks for.
public enum LastBolusForm: Sendable, Hashable {
    /// LastBolusStatusV2 (B).
    case b
    /// LastBolusStatusV3 (C).
    case c
}

/// The form of the CGM status read the app asks for.
public enum CGMStatusForm: Sendable, Hashable {
    /// CGMStatus (A).
    case a
    /// CgmStatusV2 (B).
    case b
    /// CGMStatusC: B with the sensor warm-up appended. Read only where Tandem's Mobi app reads it.
    case c
}

/// How a bolus whose outcome is unknown is settled, and how its block on new boluses lifts.
public enum UnknownOutcomeRule: Sendable, Hashable {
    /// From the pump's history, or by the user confirming they checked the pump: a pump with its own screen.
    case historyOrCheckOnPump
    /// From the pump's own records at once and on every reconnect (the bolus in progress, the last bolus
    /// naming it, the bolus-id counter, history). When they can't say, a block stays, which the user may
    /// clear in the app beside a fresh read of the pump's last bolus and IOB: a pump with no screen can't be
    /// checked.
    case pumpRecordsThenClearInApp
}

/// A pump-management action the app could own (rather than leaving it to the pump or Tandem's app).
public enum PumpManagementAction: String, Sendable, Hashable, CaseIterable {
    /// The pump's clock follows the phone's local time, time zone changes included.
    case setClock
    /// A Dexcom G6 transmitter ID set, a G6 session started, a G7 paired, a session stopped, the sensor type set,
    /// the sensor calibrated with a fingerstick.
    case cgmSession
    /// A cartridge changed and its tubing and cannula filled, from the phone.
    case cartridgeChange
    /// Insulin stopped and resumed from the phone.
    case suspendResume
    /// Unpairing tells the pump to forget the phone (DisconnectPump) before faBolus forgets the pump.
    case unpairOnPump
    /// A button that makes the pump beep and vibrate so the user can find it.
    case findMyPump
    /// A temp rate set and stopped from the phone.
    case tempBasal
    /// Control-IQ's Exercise and Sleep started and stopped from the phone.
    case controlIQActivity
    /// Control-IQ's sleep schedules changed from the phone.
    case sleepSchedule
    /// The personal profiles read whole and edited from the phone: added, duplicated, renamed, activated and
    /// deleted, their time segments and bolus settings.
    case profiles
    /// The pump's alerts and reminders set from the phone: low insulin, Auto-Off, the glucose, meal-bolus and site
    /// change reminders, the pump's CGM alerts, and its sounds and snooze.
    case pumpAlerts
    /// The pump's max bolus and basal limit set from the phone.
    case deliveryLimits
    /// Control-IQ turned on or off from the phone, with the weight and total daily insulin it works from.
    case controlIQSettings
    /// The pump's quick bolus turned on or off from the phone, with the step each press of its button adds.
    case quickBolus
    /// Tandem's Mobi app's developer-menu writes from faBolus's Debug menu: a Mobi has it only in a DEBUG build
    /// whose Debug menu turned them on (`PumpSupport.allowsDeveloperWrites`), never in a release build.
    case developerWrites
}

/// What the app does with the connected pump. One value, derived from the model, its API version and its
/// feature bits, decides it: the gates and screens ask this rather than which model it is.
///
/// These describe what this release of the app offers, not everything the pump can do. Whether a
/// particular command works on a particular pump and firmware is a separate question, answered by
/// TandemKit's support matrix.
public struct PumpCapabilities: Sendable, Hashable {
    /// This build pairs with and connects to the pump.
    public var canConnect: Bool
    /// The app may deliver a bolus to the pump: a model the build delivers to, and for a Mobi an API version
    /// inside Tandem's window. An unknown pump never receives a dose.
    public var canDeliverBolus: Bool
    /// The pump's smallest bolus, units.
    public var bolusMinimumUnits: Double
    /// A calculated dose is a whole number of these, units.
    public var bolusStepUnits: Double
    /// The largest bolus the model takes, units, when it is fixed by the model rather than set on the
    /// pump. `nil`: only the pump's own max bolus applies.
    public var bolusMaximumUnits: Double?
    /// An extended (combo) bolus is offered: part now, the rest spread over a duration, by
    /// `ExtendedBolus`'s rules. Only on a Mobi, as Tandem's Mobi app offers it; never on a t:slim, which
    /// t:connect never sends one. Delivery still needs `canDeliverBolus`.
    public var supportsExtendedBolus: Bool
    /// The last-bolus record the app reads to settle a bolus, or `nil` when it reads none (the API
    /// version isn't known: history settles it).
    public var lastBolusForm: LastBolusForm?
    /// The CGM status form read with the routine CGM reads.
    public var cgmStatusForm: CGMStatusForm
    /// The CGM status form read for the G7 grace period's time left, or `nil` when it isn't read.
    public var gracePeriodStatusForm: CGMStatusForm?
    /// UserInteraction is sent when the phone's bolus screen opens, resetting the pump's inactivity timer.
    public var sendsUserInteractionOnBolusScreen: Bool
    /// UserInteraction is sent each time the app comes to the foreground with the pump connected, and on a
    /// remote's deliberate action; one from the phone that succeeds acknowledges an active Auto-Off alert.
    public var sendsUserInteractionOnForeground: Bool
    /// Dismissing a pump alert in faBolus, on the phone or a remote, sends the pump its acknowledgement
    /// (DismissNotification) for every kind it can be sent for, and the alert shows as cleared only once the
    /// pump's next read of that kind no longer lists it. A pump without its own screen can't be cleared any
    /// other way; one with a screen is cleared there, and faBolus only tries where its class is known to act on it.
    public var acknowledgesAlertsOnDismiss: Bool
    /// The pairing codes the model accepts.
    public var pairingCodes: Set<PairingCodeKind>
    /// The pump's pairing code is fixed and worth offering to save; a t:slim shows a new code each time.
    public var hasReusablePairingCode: Bool
    /// Pairing again after an unpair needs the pump on its charging pad.
    public var repairNeedsChargingPad: Bool
    /// Where the user acts on the pump.
    public var controls: PumpControls
    /// The highest alert escalation the app may use for this model. A pump without a screen of its own needs
    /// alarms that repeat until acknowledged and sound through silent mode; a pump that sounds its own keeps
    /// every alert at one notification.
    public var maxAlertEscalation: AlertEscalation
    /// The management actions the app owns for this pump: none for a pump with its own screen, where they
    /// are done.
    public var managementActions: Set<PumpManagementAction>
    /// How the pump is read, and what its replies mean.
    public var readPlan: PumpReadPlan
    /// The cartridge's full scale, units, for drawing a gauge, when the model's cartridge size is known.
    /// Only for drawing: low and empty come from the pump (`PumpReadPlan.cartridgeLow`).
    public var cartridgeFullScaleUnits: Double?
    /// The pump's serial is checked against the FDA's recall list for the model when it is paired.
    public var checksRecallList: Bool
    /// How an unknown bolus outcome is settled and its block lifted.
    public var unknownOutcome: UnknownOutcomeRule
    /// A remote (the watch, the Live Activity) may ask for a bolus: the build's `PumpSupport.remoteDelivers`
    /// names the model. Delivery still needs `canDeliverBolus`.
    public var offersRemoteBolus: Bool

    /// The pump has its own screen. A pump without one relies on the app to show every state and
    /// setting, so screens follow this rather than assuming the pump shows things itself.
    public var hasOwnScreen: Bool { controls == .ownScreen }

    public init(
        canConnect: Bool, canDeliverBolus: Bool, bolusMinimumUnits: Double, bolusStepUnits: Double,
        bolusMaximumUnits: Double?, supportsExtendedBolus: Bool, lastBolusForm: LastBolusForm?,
        cgmStatusForm: CGMStatusForm, gracePeriodStatusForm: CGMStatusForm?, sendsUserInteractionOnBolusScreen: Bool,
        sendsUserInteractionOnForeground: Bool = false, acknowledgesAlertsOnDismiss: Bool = false,
        pairingCodes: Set<PairingCodeKind>, hasReusablePairingCode: Bool, repairNeedsChargingPad: Bool,
        controls: PumpControls, maxAlertEscalation: AlertEscalation, managementActions: Set<PumpManagementAction>,
        readPlan: PumpReadPlan = .tconnect, cartridgeFullScaleUnits: Double? = nil, checksRecallList: Bool = false,
        unknownOutcome: UnknownOutcomeRule = .historyOrCheckOnPump, offersRemoteBolus: Bool = true
    ) {
        self.canConnect = canConnect
        self.canDeliverBolus = canDeliverBolus
        self.bolusMinimumUnits = bolusMinimumUnits
        self.bolusStepUnits = bolusStepUnits
        self.bolusMaximumUnits = bolusMaximumUnits
        self.supportsExtendedBolus = supportsExtendedBolus
        self.lastBolusForm = lastBolusForm
        self.cgmStatusForm = cgmStatusForm
        self.gracePeriodStatusForm = gracePeriodStatusForm
        self.sendsUserInteractionOnBolusScreen = sendsUserInteractionOnBolusScreen
        self.sendsUserInteractionOnForeground = sendsUserInteractionOnForeground
        self.acknowledgesAlertsOnDismiss = acknowledgesAlertsOnDismiss
        self.pairingCodes = pairingCodes
        self.hasReusablePairingCode = hasReusablePairingCode
        self.repairNeedsChargingPad = repairNeedsChargingPad
        self.controls = controls
        self.maxAlertEscalation = maxAlertEscalation
        self.managementActions = managementActions
        self.readPlan = readPlan
        self.cartridgeFullScaleUnits = cartridgeFullScaleUnits
        self.checksRecallList = checksRecallList
        self.unknownOutcome = unknownOutcome
        self.offersRemoteBolus = offersRemoteBolus
    }

    /// What the app does with a `model` pump that reported `apiVersion` (`nil` before it has) and
    /// `features`, in a build that supports `support`. Pure: the one place a model's differences live.
    public static func derive(
        model: PumpModel, apiVersion: PumpAPIVersion?, features: PumpFeatures, support: PumpSupport = .thisBuild
    ) -> PumpCapabilities {
        var derived: PumpCapabilities
        switch model {
        case .tslimX2: derived = tslimX2(apiVersion: apiVersion, support: support)
        case .mobi: derived = mobi(apiVersion: apiVersion, features: features, support: support)
        case .unknown: return unidentified
        }
        if support.isThroughWatch {
            derived.canDeliverBolus = false
            derived.offersRemoteBolus = false
            derived.managementActions = []
        }
        return derived
    }

    /// The t:slim X2, as t:connect treats it. No API check: every version connects and delivers.
    private static func tslimX2(apiVersion api: PumpAPIVersion?, support: PumpSupport) -> PumpCapabilities {
        let connects = support.connects.contains(.tslimX2)
        return PumpCapabilities(
            canConnect: connects, canDeliverBolus: connects && support.delivers.contains(.tslimX2),
            bolusMinimumUnits: BolusVolume.minimumUnits, bolusStepUnits: BolusVolume.stepUnits,
            bolusMaximumUnits: nil, supportsExtendedBolus: false,
            // C at 3.1 or later, else B, as t:connect asks a t:slim. (It asks A when the version is
            // unknown; faBolus reads none then, and history settles the bolus.)
            lastBolusForm: api.map { $0 >= .v3_1 ? .c : .b },
            // B in place of A from 3.2, as t:connect does. At 4.1 or later it reads C on a pump with dynamic
            // CGM warm-up, which faBolus doesn't read yet, so A stays there.
            cgmStatusForm: api.map { $0 >= .v3_2 && $0 < .v4_1 ? .b : .a } ?? .a,
            // After a G7 grace-period alert t:connect reads B below 4.1 with no floor, and C from 4.1.
            gracePeriodStatusForm: api.map { $0 < .v4_1 ? .b : .c },
            sendsUserInteractionOnBolusScreen: api.map { $0 >= .v3_0 } ?? false,
            pairingCodes: [.legacy16, .jpake6], hasReusablePairingCode: false, repairNeedsChargingPad: false,
            controls: .ownScreen, maxAlertEscalation: .none, managementActions: [],
            offersRemoteBolus: connects && support.remoteDelivers.contains(.tslimX2))
    }

    /// Tandem's window for a Mobi: API 3.8 up to below 4.0, for connecting and bolusing, as Tandem's
    /// Mobi app has it.
    public static let mobiAPIWindow = PumpAPIVersion(major: 3, minor: 8)..<PumpAPIVersion(major: 4, minor: 0)

    /// The Mobi, as Tandem's Mobi app treats it.
    private static func mobi(
        apiVersion api: PumpAPIVersion?, features: PumpFeatures, support: PumpSupport
    ) -> PumpCapabilities {
        // Before the pump says its version, a supported Mobi may connect, and the version is checked when
        // it does; a dose needs the version known and inside the window.
        let inWindow = api.map { support.mobiAPIWindow?.contains($0) ?? true }
        let connects = support.connects.contains(.mobi) && inWindow != false
        let cgm: CGMStatusForm = features.contains(.dynamicCGMWarmUp) ? .c : .b
        var managementActions: Set<PumpManagementAction> = [
            .unpairOnPump, .findMyPump, .setClock, .cgmSession, .suspendResume, .cartridgeChange, .tempBasal,
            .controlIQActivity, .sleepSchedule, .profiles, .pumpAlerts, .deliveryLimits, .controlIQSettings,
            .quickBolus
        ]
        #if DEBUG
        if support.allowsDeveloperWrites { managementActions.insert(.developerWrites) }
        #endif
        return PumpCapabilities(
            canConnect: connects, canDeliverBolus: connects && support.delivers.contains(.mobi) && inWindow == true,
            // The 25 U maximum and the extended bolus's limits (`ExtendedBolus`) are Tandem's Mobi app's, kept as
            // named exceptions to "the app adds no limit of its own" (owner decision).
            bolusMinimumUnits: 0.05, bolusStepUnits: 0.05, bolusMaximumUnits: 25,
            // As Tandem's Mobi app offers it, behind the same checks as any bolus.
            supportsExtendedBolus: true, lastBolusForm: api.map { _ in .c }, cgmStatusForm: cgm,
            // Which form Tandem's Mobi app reads after the grace-period alert isn't known, so none is read for
            // it: the alert's time left comes from the routine CGM status read (B or C), as Tandem's Mobi app
            // takes its grace text from the status it last read.
            gracePeriodStatusForm: nil,
            // Tandem's Mobi app sends UserInteraction on each move to the foreground instead, and acknowledges
            // each alert, alarm, reminder and CGM alert to the pump when the user dismisses it.
            sendsUserInteractionOnBolusScreen: false, sendsUserInteractionOnForeground: true,
            acknowledgesAlertsOnDismiss: true,
            pairingCodes: [.jpake6], hasReusablePairingCode: true, repairNeedsChargingPad: true,
            // No screen: its alarms repeat until acknowledged and may sound through silent mode.
            // Unpairing tells the pump, and Find My Pump shows on every Mobi, as in Tandem's Mobi app (which
            // reads no feature bit for it). Its clock, its Dexcom sensor, stopping and resuming insulin and its
            // cartridge are managed from the phone: it has no screen to do any of them on. So are a temp rate,
            // Control-IQ's Exercise and Sleep and its sleep schedules, as Tandem's Mobi app sets them from its
            // Actions screen, its personal profiles, its alerts and reminders, its delivery limits, its
            // Control-IQ settings and its quick bolus.
            controls: .phoneIsDisplay, maxAlertEscalation: .critical, managementActions: managementActions,
            readPlan: .mobi,
            // A Mobi cartridge holds 200 U (the owner's figure; no Tandem document we have states it).
            cartridgeFullScaleUnits: 200, checksRecallList: true, unknownOutcome: .pumpRecordsThenClearInApp,
            offersRemoteBolus: connects && support.remoteDelivers.contains(.mobi))
    }

    /// Nothing is offered until the model is known. The bolus sizes are the Tandem ones, so an amount
    /// shown before a pump is identified is judged as it was.
    private static let unidentified = PumpCapabilities(
        canConnect: false, canDeliverBolus: false, bolusMinimumUnits: BolusVolume.minimumUnits,
        bolusStepUnits: BolusVolume.stepUnits, bolusMaximumUnits: nil, supportsExtendedBolus: false,
        lastBolusForm: nil, cgmStatusForm: .a, gracePeriodStatusForm: nil, sendsUserInteractionOnBolusScreen: false,
        pairingCodes: [], hasReusablePairingCode: false, repairNeedsChargingPad: false, controls: .unidentified,
        maxAlertEscalation: .none, managementActions: [], offersRemoteBolus: false)

    /// A t:slim X2 before its API version is known.
    public static let tslimX2 = PumpModel.tslimX2.capabilities

    /// A Mobi before its API version is known.
    public static let mobi = PumpModel.mobi.capabilities

    /// Nothing is offered until the model is known.
    public static let unknown = PumpModel.unknown.capabilities
}
