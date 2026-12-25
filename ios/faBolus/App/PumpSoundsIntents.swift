import AppIntents
import PhoneApp
import faBolusCore

// The pump's own sounds from a Shortcut or a Focus, on a pump whose sounds are set from the phone: each kind chosen
// on its own, or left as the pump has it. The write is the Pump sounds & snooze screen's, through the same policy
// and session (`AppModel.runPumpSoundsShortcut`, `AppModel.pumpSoundsFocusChanged`).

/// One kind's sound. "No Change" is a choice of its own, and the default, so a kind the user didn't set is never sent.
enum PumpSoundAppEnum: String, AppEnum {
    case noChange, loudBeep, mediumBeep, lowBeep, vibrate

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Pump Sound" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .noChange: "No Change", .loudBeep: "Loud Beep", .mediumBeep: "Medium Beep", .lowBeep: "Low Beep",
            .vibrate: "Vibrate"
        ]
    }

    var option: PumpSoundOption? {
        switch self {
        case .noChange: return nil
        case .loudBeep: return .beep
        case .mediumBeep: return .mediumBeep
        case .lowBeep: return .lowBeep
        case .vibrate: return .vibrate
        }
    }
}

/// The CGM alerts' sound: the pump keeps profiles for these, not the beeps' volumes.
enum PumpCGMSoundAppEnum: String, AppEnum {
    case noChange, beep, repeatingLows, softBeep, vibrate

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Pump CGM Alert Sound" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .noChange: "No Change", .beep: "Beep", .repeatingLows: "Beep, Repeating Lows", .softBeep: "Soft Beep",
            .vibrate: "Vibrate"
        ]
    }

    var sound: PumpCGMSound? {
        switch self {
        case .noChange: return nil
        case .beep: return .normal
        case .repeatingLows: return .repeatingLows
        case .softBeep: return .soft
        case .vibrate: return .vibrate
        }
    }
}

extension PumpSoundsAsk {
    init(
        alarms: PumpSoundAppEnum, alerts: PumpSoundAppEnum, cgm: PumpCGMSoundAppEnum, reminders: PumpSoundAppEnum,
        bolus: PumpSoundAppEnum, quickBolus: PumpSoundAppEnum
    ) {
        let kinds: [PumpSoundCategory: PumpSoundAppEnum] = [
            .alarms: alarms, .alerts: alerts, .reminders: reminders, .bolus: bolus, .quickBolus: quickBolus
        ]
        self.init(sounds: kinds.compactMapValues(\.option), cgm: cgm.sound)
    }
}

struct SetPumpSoundsIntent: AppIntent {
    static var title: LocalizedStringResource { "Set Pump Sounds" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Sets how a pump with no screen of its own sounds, for each kind of alert: a loud, medium or low beep, or \
            vibrate. A kind left at No Change keeps the pump's own. Works once Change the pump's sounds is on in \
            faBolus's Settings › Focus & Shortcuts. The sounds stay until something changes them. Gives True when the pump then \
            reports them; a run that didn't set them posts a notice.
            """)
    }

    // As for Exercise and Sleep: only a shortcut or automation the user made runs it, on a locked iPhone too, and
    // only once the user has turned it on in faBolus.
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    static var openAppWhenRun: Bool { false }
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Pump Alarms", default: .noChange)
    var alarms: PumpSoundAppEnum
    @Parameter(title: "Pump Alerts", default: .noChange)
    var alerts: PumpSoundAppEnum
    @Parameter(title: "CGM Alerts", default: .noChange)
    var cgm: PumpCGMSoundAppEnum
    @Parameter(title: "Pump Reminders", default: .noChange)
    var reminders: PumpSoundAppEnum
    @Parameter(title: "Bolus", default: .noChange)
    var bolus: PumpSoundAppEnum
    @Parameter(title: "Quick Bolus", default: .noChange)
    var quickBolus: PumpSoundAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("Set pump sounds") {
            \.$alarms
            \.$alerts
            \.$cgm
            \.$reminders
            \.$bolus
            \.$quickBolus
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let ask = PumpSoundsAsk(
            alarms: alarms, alerts: alerts, cgm: cgm, reminders: reminders, bolus: bolus, quickBolus: quickBolus)
        let result = try await IntentHost.requireModel().runPumpSoundsShortcut(ask)
        return .result(value: result.succeeded, dialog: "\(result.message)")
    }
}
