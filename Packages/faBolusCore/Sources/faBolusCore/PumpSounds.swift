import Foundation

/// The pump's own sounds and its alert snooze, set from the phone on a pump with no screen of its own, following
/// Tandem's Mobi app's Pump Sounds screen: a beep or vibrate for each kind of sound the pump makes, the sound of its
/// CGM alerts, and the snooze. These are the pump's sounds only; faBolus's own alerts on the phone keep their own
/// sounds whatever the pump is set to. None of these changes delivery.
public enum PumpSoundRules {
    /// The sounds offered for every kind, loudest first. Tandem's Mobi app offers only the loudest beep or vibrate; the
    /// medium and low beeps are the pump's own volumes, offered here by the owner's decision though no Mobi is on
    /// record taking them, so the screen says they are untested.
    public static let soundChoices = PumpSoundOption.allCases.map(\.rawValue)
    /// The CGM alerts' sounds Tandem's Mobi app offers, in its order, then the pump's soft profile, its only quieter
    /// beep for them, offered as the medium and low beeps are.
    public static let cgmChoices: [PumpCGMSound] = [.normal, .vibrate, .repeatingLows, .soft]
    /// The snooze lengths Tandem's Mobi app offers, minutes, 0 for off.
    public static let snoozeChoices = [0, 10, 20, 30]
    /// The CGM sound's bit in the sounds write's mask, as Tandem's Mobi app sets it (bit 7). pumpX2's enum gives 0x40,
    /// which is the fill-tubing sound's bit.
    static let cgmChangeBit = 0x80
    /// What the sounds write sends for the button and fill-tubing sounds, which faBolus doesn't offer, with their
    /// bits clear so the pump keeps its own: 4, the unknown option Tandem's Mobi app sends there. pumpX2's captures
    /// with a status-0 reply send 0 instead, and whether a Mobi takes 4 is on no record; if it refuses, this is the
    /// one value to change.
    public static let unofferedSound = 4
}

/// One sound as the pump keeps it (its PumpGlobals reply, bytes 7-13, and the sounds write): the raw values are the
/// pump's. A value past `vibrate` is one Tandem's Mobi app calls unknown.
public enum PumpSoundOption: Int, Sendable, Hashable, Codable, CaseIterable {
    case beep = 0
    case mediumBeep = 1
    case lowBeep = 2
    case vibrate = 3
}

/// The kinds of sound faBolus sets, in the order Tandem's Mobi app lists them. The button and fill-tubing sounds
/// the pump also keeps aren't offered by the app, and are sent back marked unchanged.
public enum PumpSoundCategory: String, Sendable, Hashable, Codable, CaseIterable {
    /// The app's General row: the bolus sound.
    case bolus
    case quickBolus
    case alarms
    case alerts
    case reminders

    /// The category's bit in the sounds write's mask (Tandem's Mobi app's `AnnunciationSettingsModifiedBitmask`).
    var changeBit: Int {
        switch self {
        case .quickBolus: return 0x02
        case .bolus: return 0x04
        case .reminders: return 0x08
        case .alerts: return 0x10
        case .alarms: return 0x20
        }
    }
}

/// The sound of the pump's CGM alerts, as the pump reports it (CGMHardwareInfo's byte 16 on a Mobi) and the sounds
/// write sends it (byte 7). The raw values are the pump's.
public enum PumpCGMSound: Int, Sendable, Hashable, Codable, CaseIterable {
    case vibrate = 0
    case soft = 1
    case normal = 2
    /// Dexcom's profile that keeps repeating its low alerts.
    case repeatingLows = 3
}

/// The pump's sounds as it last reported them (PumpGlobals, op 87), each the pump's raw value.
public struct PumpSounds: Sendable, Hashable, Codable {
    public var quickBolus: Int
    public var bolus: Int
    public var reminders: Int
    public var alerts: Int
    public var alarms: Int

    public init(quickBolus: Int, bolus: Int, reminders: Int, alerts: Int, alarms: Int) {
        self.quickBolus = quickBolus
        self.bolus = bolus
        self.reminders = reminders
        self.alerts = alerts
        self.alarms = alarms
    }

    public subscript(category: PumpSoundCategory) -> Int {
        get {
            switch category {
            case .quickBolus: return quickBolus
            case .bolus: return bolus
            case .reminders: return reminders
            case .alerts: return alerts
            case .alarms: return alarms
            }
        }
        set {
            switch category {
            case .quickBolus: quickBolus = newValue
            case .bolus: bolus = newValue
            case .reminders: reminders = newValue
            case .alerts: alerts = newValue
            case .alarms: alarms = newValue
            }
        }
    }
}

extension PumpAlertSnooze {
    /// The snooze as the screen shows it, minutes, 0 for off: a snooze that is off shows off whatever length it
    /// keeps, as Tandem's Mobi app shows it.
    public var shownMinutes: Int { enabled ? minutes : 0 }
}

/// The snooze to be saved (SetPumpAlertSnooze): on with its minutes, or off, sent with 0 minutes as Tandem's Mobi app
/// sends it.
public struct PumpSnoozeChange: Sendable, Hashable {
    public let enabled: Bool
    public let minutes: Int

    /// Nil when nothing changed from the pump's last report, or for a length Tandem's Mobi app wouldn't offer. The
    /// write carries no mask, so with nothing read the choice is simply sent.
    public init?(minutes: Int, current: PumpAlertSnooze?) {
        guard current?.shownMinutes != minutes, PumpSoundRules.snoozeChoices.contains(minutes) else { return nil }
        self.enabled = minutes != 0
        self.minutes = minutes
    }
}

/// The sounds to be saved (SetPumpSounds), with the mask of what changed from the pump's last report, as Tandem's
/// Mobi app marks it.
public struct PumpSoundsChange: Sendable, Hashable {
    /// Every category's sound: the changed ones as chosen, the rest as the pump reported them.
    public let sounds: PumpSounds
    public let cgm: PumpCGMSound
    public let changes: Int

    /// Nil until both the sounds and the CGM sound have been read, when nothing changed, or for a choice faBolus
    /// doesn't offer (`PumpSoundRules`). Every byte is sent, so a sound the user didn't see would be written blind:
    /// both reads are needed. A sound the pump already holds off the list goes back as it is, unmarked.
    public init?(sounds: PumpSounds, cgm: PumpCGMSound, current: PumpSounds?, currentCGM: PumpCGMSound?) {
        guard let current, let currentCGM else { return nil }
        var changes = 0
        for category in PumpSoundCategory.allCases where sounds[category] != current[category] {
            guard PumpSoundRules.soundChoices.contains(sounds[category]) else { return nil }
            changes |= category.changeBit
        }
        if cgm != currentCGM {
            guard PumpSoundRules.cgmChoices.contains(cgm) else { return nil }
            changes |= PumpSoundRules.cgmChangeBit
        }
        guard changes != 0 else { return nil }
        self.sounds = sounds
        self.cgm = cgm
        self.changes = changes
    }
}

/// The snooze, the sounds and the CGM sound as the reads after a save found them, each nil when its read didn't come
/// back whole.
public struct PumpSoundsReport: Sendable, Hashable {
    public let snooze: PumpAlertSnooze?
    public let sounds: PumpSounds?
    public let cgm: PumpCGMSound?

    public init(snooze: PumpAlertSnooze?, sounds: PumpSounds?, cgm: PumpCGMSound?) {
        self.snooze = snooze
        self.sounds = sounds
        self.cgm = cgm
    }
}

/// How saving the snooze and the sounds went: `nil` for a write not asked for. The sounds go only once the snooze,
/// when it changed, is taken, as Tandem's Mobi app sends them. A write the pump took counts as accepted only when
/// what it changed was read back whole after it; otherwise it is unconfirmed.
public struct PumpSoundsSave: Sendable, Hashable {
    public let snooze: PumpWriteOutcome?
    public let sounds: PumpWriteOutcome?
    /// The reads after the writes; nil when nothing was sent. The words and the screen come from this, not from the
    /// app's copy, which hears of the reads a moment later.
    public let after: PumpSoundsReport?
    /// TandemKit wouldn't build a request from the values, so nothing was sent.
    public let notBuilt: Bool

    public init(
        snooze: PumpWriteOutcome?, sounds: PumpWriteOutcome?, after: PumpSoundsReport? = nil, notBuilt: Bool = false
    ) {
        self.snooze = snooze
        self.sounds = sounds
        self.after = after
        self.notBuilt = notBuilt
    }

    /// Nothing sent: each write asked for is marked not sent.
    public static func notSent(snooze: PumpSnoozeChange?, sounds: PumpSoundsChange?, notBuilt: Bool = false)
        -> PumpSoundsSave
    {
        PumpSoundsSave(
            snooze: snooze.map { _ in .notSent }, sounds: sounds.map { _ in .notSent }, notBuilt: notBuilt)
    }
}

/// faBolus's words for the pump's sounds and snooze. The screen says that they are the pump's alone: a Mobi's alerts
/// also come to the phone, and those keep faBolus's own sounds.
public enum PumpSoundsCopy {
    public static let title = "Pump sounds & volume"
    public static let alertsHeader = "When the pump needs you"
    public static let save = "Save"
    public static let notRead = "Not read yet"
    public static let footer =
        "These are the sounds the pump itself makes. They don't change faBolus's alerts on this phone, which keep "
        + "their own sounds even when the pump is set to vibrate."
    /// Said on the screen because a level the pump keeps isn't proof of what it plays.
    public static let volumeFooter =
        "The medium, low and soft beeps aren't in Tandem's app and haven't been tested on a real Mobi: after choosing "
        + "one, make sure you hear it. The pump has one quieter beep for its CGM alerts, which include urgent low."

    public static func categoryTitle(_ category: PumpSoundCategory) -> String {
        switch category {
        case .bolus: return "Bolus"
        case .quickBolus: return "Quick bolus"
        case .alarms: return "Pump alarms"
        case .alerts: return "Pump alerts"
        case .reminders: return "Pump reminders"
        }
    }
    public static let cgmTitle = "CGM alerts"
    public static let snoozeTitle = "Snooze"

    /// A sound as the pump keeps it. Each beep is named by its volume, though Tandem's Mobi app shows every beep
    /// alike, so a value the pump holds shows as it is.
    public static func soundText(_ raw: Int) -> String {
        switch PumpSoundOption(rawValue: raw) {
        case .beep: return "Loud beep"
        case .mediumBeep: return "Medium beep"
        case .lowBeep: return "Low beep"
        case .vibrate: return "Vibrate"
        case nil: return "Not known"
        }
    }
    public static func cgmText(_ sound: PumpCGMSound) -> String {
        switch sound {
        case .normal: return "Beep"
        case .soft: return "Soft beep"
        case .vibrate: return "Vibrate"
        case .repeatingLows: return "Beep, repeating lows"
        }
    }
    public static func snoozeText(_ minutes: Int) -> String { minutes == 0 ? "Off" : "\(minutes) min" }

    /// What the pump reports after a save it took, from the reads after it.
    public static func saved(_ after: PumpSoundsReport) -> String {
        guard let snooze = after.snooze else { return "Saved. What shows is what the pump reports." }
        let minutes = snooze.shownMinutes
        let word = minutes == 0 ? "off" : "at \(minutes) min"
        return "Saved. The pump reports its snooze \(word), and the sounds shown here."
    }
    public static let notSaved = "The pump didn't save the change. What shows is what the pump has."
    public static let snoozeOnly =
        "The pump saved the snooze but not the sounds. What shows is what the pump has."
    public static let unconfirmed =
        "The pump didn't confirm the change, or its settings couldn't be read back. What shows is the pump's last "
        + "report; open this screen again to check."
    public static let notSent = "Nothing was sent to the pump."
    public static let notSentChoice =
        "Nothing was sent to the pump. Choose one of the settings listed, once the pump's own have been read."
    public static let notSentBusy =
        "faBolus didn't send it: the pump is out of reach, or busy with a bolus or another change to its sounds. "
        + "Try again once it's done."
}
