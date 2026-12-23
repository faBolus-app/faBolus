import Foundation

/// A value with the time it was measured, by the phone's clock (epoch seconds). The watch judges how old a
/// value is as `status.sentAt - at` plus the time since the status arrived, so a difference between the two
/// clocks doesn't make a value look fresher or older than it is.
public struct Timed<Value: Sendable & Hashable>: Sendable, Hashable {
    public var value: Value
    public var at: Int
    public init(_ value: Value, at: Int) {
        self.value = value
        self.at = at
    }
}

public struct GlucoseReading: Sendable, Hashable {
    public var mgdl: Int
    public var trend: TrendToken?
    /// From the backup CGM source rather than the pump.
    public var backup: Bool
    /// Why the pump says this reading shouldn't correct a dose, or `nil` when it may.
    public var caution: GlucoseCautionToken?
    public init(mgdl: Int, trend: TrendToken?, backup: Bool, caution: GlucoseCautionToken? = nil) {
        self.mgdl = mgdl
        self.trend = trend
        self.backup = backup
        self.caution = caution
    }
}

public struct BatteryReading: Sendable, Hashable {
    public var percent: Int
    /// `nil` when the pump didn't say.
    public var charging: Bool?
    public init(percent: Int, charging: Bool?) {
        self.percent = percent
        self.charging = charging
    }
}

public enum BasalReading: Sendable, Hashable {
    case active(milliunitsPerHour: Int)
    /// A temp rate set on the pump: the rate delivered, and its percent of the profile's rate once read. On
    /// the wire, `active` with `tempRate` (and `tempPercent`).
    case tempRate(milliunitsPerHour: Int, percent: Int?)
    case suspended
    /// Basal-IQ has stopped basal for a predicted low; a bolus still goes. On the wire, `active` at 0 with
    /// `basalIQ`, so a remote that doesn't know it shows no basal and doesn't take it as suspended.
    case basalIQSuspended
}

/// When the CGM sensor started and was last calibrated, as epoch seconds, while a session runs. Either is
/// absent when the pump reports it unset.
public struct CGMSessionTimes: Sendable, Hashable {
    public var startedAt: Int?
    public var lastCalibrationAt: Int?
    /// When the session ends, where the phone shows its time left; absent on the wire elsewhere.
    public var endsAt: Int?

    public init(startedAt: Int?, lastCalibrationAt: Int?, endsAt: Int? = nil) {
        self.startedAt = startedAt
        self.lastCalibrationAt = lastCalibrationAt
        self.endsAt = endsAt
    }
}

/// The pump calculator's settings for its active profile and time segment.
public struct CalculatorSettings: Sendable, Hashable {
    /// Grams of carbohydrate per unit, times 1000 (a ratio of 7.5 g/U is 7500).
    public var carbRatioMilligramsPerUnit: Int
    /// mg/dL lowered per unit.
    public var correctionFactor: Int
    public var targetMgdl: Int
    public var maxBolusMilliunits: Int
    /// Carbs are off on the pump: the calculator's food entry is insulin units, and the carb ratio isn't
    /// used (0). Absent is false.
    public var carbsOff: Bool
    public init(
        carbRatioMilligramsPerUnit: Int, correctionFactor: Int, targetMgdl: Int, maxBolusMilliunits: Int,
        carbsOff: Bool = false
    ) {
        self.carbRatioMilligramsPerUnit = carbRatioMilligramsPerUnit
        self.correctionFactor = correctionFactor
        self.targetMgdl = targetMgdl
        self.maxBolusMilliunits = maxBolusMilliunits
        self.carbsOff = carbsOff
    }
}

public struct ControlIQReading: Sendable, Hashable {
    public var enabled: Bool
    public var activity: ActivityToken
    public init(enabled: Bool, activity: ActivityToken) {
        self.enabled = enabled
        self.activity = activity
    }
}

/// The bolus the pump says it is delivering, whichever surface started it. A remote may always cancel it.
public struct ActiveBolus: Sendable, Hashable {
    /// Every unit asked for, the later part of an extended bolus included.
    public var requestedMilliunits: Int
    public var deliveredMilliunits: Int?
    /// When delivery started.
    public var startedAt: Int
    /// The later part, for an extended bolus; `nil` for a bolus all now. Absent on the wire for one all now.
    public var extended: ExtendedPart?
    public init(requestedMilliunits: Int, deliveredMilliunits: Int?, startedAt: Int, extended: ExtendedPart? = nil) {
        self.requestedMilliunits = requestedMilliunits
        self.deliveredMilliunits = deliveredMilliunits
        self.startedAt = startedAt
        self.extended = extended
    }
}

/// An extended bolus's later part: its units, spread over a duration from when the bolus started. While
/// only this part runs the bolus is still going, for hours, and a remote still offers its Cancel.
public struct ExtendedPart: Sendable, Hashable {
    public var laterMilliunits: Int
    public var durationSeconds: Int
    public init(laterMilliunits: Int, durationSeconds: Int) {
        self.laterMilliunits = laterMilliunits
        self.durationSeconds = durationSeconds
    }
}

/// An extended bolus's later part running beside another bolus (`active`, which a Cancel stops first): its
/// units, spread over a duration from `startedAt`. A remote shows it and keeps its Cancel; the phone says
/// whether a bolus may start meanwhile.
public struct LaterPart: Sendable, Hashable {
    public var laterMilliunits: Int
    public var durationSeconds: Int
    public var startedAt: Int
    public init(laterMilliunits: Int, durationSeconds: Int, startedAt: Int) {
        self.laterMilliunits = laterMilliunits
        self.durationSeconds = durationSeconds
        self.startedAt = startedAt
    }
}

/// The pump takes an extended bolus from this remote: part of the food's insulin now and the rest over a duration, by
/// the rules in the contract (its `extended_oracle_fixtures.jsonl`). Only a phone that reads a request's `extended`
/// sends this, so a remote never asks one that doesn't for an extended bolus.
public struct ExtendedBolusOffer: Sendable, Hashable {
    /// The longest duration the pump's Control-IQ state allows, seconds.
    public var longestSeconds: Int
    /// The pump's bolus step, milliunits: each part is rounded down to it.
    public var stepMilliunits: Int
    public init(longestSeconds: Int, stepMilliunits: Int) {
        self.longestSeconds = longestSeconds
        self.stepMilliunits = stepMilliunits
    }
}

/// An alert the phone holds and has announced. The watch mirrors exactly this list.
public struct AlertItem: Sendable, Hashable {
    /// The phone's identifier; a dismiss names it.
    public var id: String
    public var title: String
    public var body: String
    public var severity: SeverityToken
    public var intent: WatchIntentToken
    /// A pump alert the pump may let a remote dismiss.
    public var dismissable: Bool
    /// What the remote may offer on it, answered with `alertAction` (the missed-meal alert's Bolus and
    /// Dismiss). Absent is none.
    public var actions: [AlertActionToken]
    /// Carbs (grams) or food units (milliunits, with carbs off) the remote's bolus entry starts with when it
    /// answers Bolus, only when the user turned pre-fill on. Absent is an empty entry.
    public var prefillCarbs: Int?
    public var prefillFoodMilliunits: Int?
    public init(
        id: String, title: String, body: String, severity: SeverityToken, intent: WatchIntentToken, dismissable: Bool,
        actions: [AlertActionToken] = [], prefillCarbs: Int? = nil, prefillFoodMilliunits: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.severity = severity
        self.intent = intent
        self.dismissable = dismissable
        self.actions = actions
        self.prefillCarbs = prefillCarbs
        self.prefillFoodMilliunits = prefillFoodMilliunits
    }
}

/// The frequent message: every live value with its measurement time. Sent on every change, as the answer to
/// a poll, and when the watch connects. It names no request: the watch takes any status.
public struct StatusPayload: Sendable, Hashable {
    /// When the phone built it, by the phone's clock.
    public var sentAt: Int
    /// The revision of the config the phone holds now. A watch holding another one asks for the config.
    public var configRevision: String
    public var pumpLink: PumpLinkToken
    public var glucose: Timed<GlucoseReading>?
    public var insulinOnBoardMilliunits: Timed<Int>?
    public var reservoirMilliunits: Timed<Int>?
    /// The cartridge's size, for drawing a level: only where the pump model's is known (`fullMU`), never guessed.
    public var reservoirFullMilliunits: Int?
    /// The pump says the cartridge is low. Absent on the wire when it doesn't.
    public var reservoirLow: Bool
    public var battery: Timed<BatteryReading>?
    public var basal: Timed<BasalReading>?
    /// The last bolus the pump reports, measured at when it was given.
    public var lastBolusMilliunits: Timed<Int>?
    public var calculator: Timed<CalculatorSettings>?
    public var controlIQ: Timed<ControlIQReading>?
    public var maxBasalMilliunitsPerHour: Timed<Int>?
    /// The CGM session's times, while one runs.
    public var cgmSession: Timed<CGMSessionTimes>?
    /// When Control-IQ last gave an automatic correction bolus, from the pump's history: on the wire, an
    /// object holding only `at`. Absent when none is known.
    public var lastAutoCorrectionAt: Int?
    /// `nil` when a remote may start a bolus now.
    public var bolusBlock: BolusBlockToken?
    public var activeBolus: ActiveBolus?
    public var alerts: [AlertItem]
    /// The user's remote bolus size limit, when one is set.
    public var remoteLimitMilliunits: Int?
    /// The pump takes an extended bolus from this remote; `nil` when it doesn't.
    public var extendedOffer: ExtendedBolusOffer?
    /// An unknown outcome blocks a bolus (`outcomeUnknown`) on a pump with no screen of its own, and the remote
    /// may review it beside a fresh read of the pump and clear its block (`reviewUnknown`, `clearUnknown`).
    /// False on a pump with its own screen, where it is checked on the pump.
    public var unknownReviewable: Bool
    /// The pump has no screen of its own (its display is the phone): the remote's own words never send the
    /// user to the pump to check, clear or stop anything. False for a pump with one, or not yet identified.
    public var noPumpScreen: Bool
    /// An extended bolus's later part running beside the bolus in `activeBolus`; `nil` otherwise (an extended
    /// bolus running alone is `activeBolus` with its `extended`).
    public var laterPart: LaterPart?

    public init(
        sentAt: Int, configRevision: String, pumpLink: PumpLinkToken, glucose: Timed<GlucoseReading>? = nil,
        insulinOnBoardMilliunits: Timed<Int>? = nil, reservoirMilliunits: Timed<Int>? = nil,
        battery: Timed<BatteryReading>? = nil, basal: Timed<BasalReading>? = nil,
        lastBolusMilliunits: Timed<Int>? = nil, calculator: Timed<CalculatorSettings>? = nil,
        controlIQ: Timed<ControlIQReading>? = nil, maxBasalMilliunitsPerHour: Timed<Int>? = nil,
        cgmSession: Timed<CGMSessionTimes>? = nil, lastAutoCorrectionAt: Int? = nil, bolusBlock: BolusBlockToken?,
        activeBolus: ActiveBolus? = nil,
        alerts: [AlertItem] = [],
        remoteLimitMilliunits: Int? = nil, extendedOffer: ExtendedBolusOffer? = nil, unknownReviewable: Bool = false,
        noPumpScreen: Bool = false, laterPart: LaterPart? = nil, reservoirFullMilliunits: Int? = nil,
        reservoirLow: Bool = false
    ) {
        self.sentAt = sentAt
        self.configRevision = configRevision
        self.pumpLink = pumpLink
        self.glucose = glucose
        self.insulinOnBoardMilliunits = insulinOnBoardMilliunits
        self.reservoirMilliunits = reservoirMilliunits
        self.reservoirFullMilliunits = reservoirFullMilliunits
        self.reservoirLow = reservoirLow
        self.battery = battery
        self.basal = basal
        self.lastBolusMilliunits = lastBolusMilliunits
        self.calculator = calculator
        self.controlIQ = controlIQ
        self.maxBasalMilliunitsPerHour = maxBasalMilliunitsPerHour
        self.cgmSession = cgmSession
        self.lastAutoCorrectionAt = lastAutoCorrectionAt
        self.bolusBlock = bolusBlock
        self.activeBolus = activeBolus
        self.alerts = alerts
        self.remoteLimitMilliunits = remoteLimitMilliunits
        self.extendedOffer = extendedOffer
        self.unknownReviewable = unknownReviewable
        self.noPumpScreen = noPumpScreen
        self.laterPart = laterPart
    }
}

extension StatusPayload {
    var wire: WireValue {
        var w = FieldWriter()
        w.set("sentAt", sentAt)
        w.set("configRevision", configRevision)
        w.set("pumpLink", pumpLink.rawValue)
        w.set(
            "glucose",
            glucose.map {
                timed($0) { g, w in
                    w.set("mgdl", g.mgdl)
                    w.set("trend", g.trend?.rawValue)
                    w.set("backup", g.backup)
                    w.set("caution", g.caution?.rawValue)
                }
            })
        w.set("iob", insulinOnBoardMilliunits.map { timed($0) { v, w in w.set("mU", v) } })
        w.set(
            "reservoir",
            reservoirMilliunits.map {
                timed($0) { v, w in
                    w.set("mU", v)
                    w.set("fullMU", reservoirFullMilliunits)
                    w.set("low", reservoirLow ? true : nil)
                }
            })
        w.set(
            "battery",
            battery.map {
                timed($0) { b, w in
                    w.set("percent", b.percent)
                    w.set("charging", b.charging)
                }
            })
        w.set(
            "basal",
            basal.map {
                timed($0) { b, w in
                    switch b {
                    case .active(let rate):
                        w.set("suspended", false)
                        w.set("mUPerHour", rate)
                    case .tempRate(let rate, let percent):
                        w.set("suspended", false)
                        w.set("mUPerHour", rate)
                        w.set("tempRate", true)
                        w.set("tempPercent", percent)
                    case .suspended:
                        w.set("suspended", true)
                    case .basalIQSuspended:
                        w.set("suspended", false)
                        w.set("mUPerHour", 0)
                        w.set("basalIQ", true)
                    }
                }
            })
        w.set("lastBolus", lastBolusMilliunits.map { timed($0) { v, w in w.set("mU", v) } })
        w.set(
            "calculator",
            calculator.map {
                timed($0) { c, w in
                    w.set("carbRatioMg", c.carbRatioMilligramsPerUnit)
                    w.set("isf", c.correctionFactor)
                    w.set("target", c.targetMgdl)
                    w.set("maxBolusMU", c.maxBolusMilliunits)
                    if c.carbsOff { w.set("carbsOff", true) }
                }
            })
        w.set(
            "controlIQ",
            controlIQ.map {
                timed($0) { c, w in
                    w.set("enabled", c.enabled)
                    w.set("activity", c.activity.rawValue)
                }
            })
        w.set("maxBasal", maxBasalMilliunitsPerHour.map { timed($0) { v, w in w.set("mUPerHour", v) } })
        w.set(
            "cgmSession",
            cgmSession.map {
                timed($0) { c, w in
                    w.set("startedAt", c.startedAt)
                    w.set("lastCalibrationAt", c.lastCalibrationAt)
                    w.set("endsAt", c.endsAt)
                }
            })
        w.set(
            "lastAutoCorrection",
            lastAutoCorrectionAt.map {
                var o = FieldWriter()
                o.set("at", $0)
                return o.value
            })
        var bolus = FieldWriter()
        bolus.set("canBolus", bolusBlock == nil)
        bolus.set("blockReason", bolusBlock?.rawValue)
        if let active = activeBolus {
            var a = FieldWriter()
            a.set("requestedMU", active.requestedMilliunits)
            a.set("deliveredMU", active.deliveredMilliunits)
            a.set("startedAt", active.startedAt)
            if let extended = active.extended {
                var e = FieldWriter()
                e.set("laterMU", extended.laterMilliunits)
                e.set("durationSec", extended.durationSeconds)
                a.set("extended", e.value)
            }
            bolus.set("active", a.value)
        }
        bolus.set("remoteLimitMU", remoteLimitMilliunits)
        if let offer = extendedOffer {
            var o = FieldWriter()
            o.set("longestSec", offer.longestSeconds)
            o.set("stepMU", offer.stepMilliunits)
            bolus.set("extended", o.value)
        }
        // Absent when false, so a status reads the same to a remote from before it.
        bolus.set("reviewUnknown", unknownReviewable ? true : nil)
        if let later = laterPart {
            var l = FieldWriter()
            l.set("laterMU", later.laterMilliunits)
            l.set("durationSec", later.durationSeconds)
            l.set("startedAt", later.startedAt)
            bolus.set("laterPart", l.value)
        }
        w.set("bolus", bolus.value)
        w.set("alerts", .array(alerts.map(\.wire)))
        // Absent for a pump with its own screen, so a status reads the same to a remote from before it.
        w.set("pumpScreen", noPumpScreen ? false : nil)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        sentAt = try r.int("sentAt", in: epochRange)
        configRevision = try r.id("configRevision")
        pumpLink = try r.token("pumpLink", as: PumpLinkToken.self)
        glucose = try r.optionalObject("glucose").map { g throws(DecodeError) in
            Timed(
                GlucoseReading(
                    mgdl: try g.int("mgdl", in: glucoseRange), trend: try g.optionalToken("trend", as: TrendToken.self),
                    backup: try g.bool("backup"), caution: try g.optionalToken("caution", as: GlucoseCautionToken.self)),
                at: try g.int("at", in: epochRange))
        }
        insulinOnBoardMilliunits = try r.optionalObject("iob").map { o throws(DecodeError) in
            Timed(try o.int("mU", in: milliunitRange), at: try o.int("at", in: epochRange))
        }
        reservoirMilliunits = try r.optionalObject("reservoir").map { o throws(DecodeError) in
            Timed(try o.int("mU", in: milliunitRange), at: try o.int("at", in: epochRange))
        }
        let cartridge = try r.optionalObject("reservoir")
        reservoirFullMilliunits = try cartridge?.optionalInt("fullMU", in: 1...WireLimits.maxMilliunits)
        reservoirLow = try cartridge?.optionalBool("low") ?? false
        battery = try r.optionalObject("battery").map { o throws(DecodeError) in
            Timed(
                BatteryReading(percent: try o.int("percent", in: 0...100), charging: try o.optionalBool("charging")),
                at: try o.int("at", in: epochRange))
        }
        basal = try r.optionalObject("basal").map { o throws(DecodeError) in
            let reading: BasalReading
            if try o.bool("suspended") {
                reading = .suspended
            } else {
                let rate = try o.int("mUPerHour", in: milliunitRange)
                if try o.optionalBool("basalIQ") == true {
                    reading = .basalIQSuspended
                } else if try o.optionalBool("tempRate") == true {
                    reading = .tempRate(
                        milliunitsPerHour: rate, percent: try o.optionalInt("tempPercent", in: WireLimits.tempPercent))
                } else {
                    reading = .active(milliunitsPerHour: rate)
                }
            }
            return Timed(reading, at: try o.int("at", in: epochRange))
        }
        lastBolusMilliunits = try r.optionalObject("lastBolus").map { o throws(DecodeError) in
            Timed(try o.int("mU", in: milliunitRange), at: try o.int("at", in: epochRange))
        }
        calculator = try r.optionalObject("calculator").map { o throws(DecodeError) in
            Timed(
                CalculatorSettings(
                    carbRatioMilligramsPerUnit: try o.int("carbRatioMg", in: WireLimits.carbRatioMilligrams),
                    correctionFactor: try o.int("isf", in: WireLimits.calculatorMgdl),
                    targetMgdl: try o.int("target", in: WireLimits.calculatorMgdl),
                    maxBolusMilliunits: try o.int("maxBolusMU", in: milliunitRange),
                    carbsOff: try o.optionalBool("carbsOff") ?? false),
                at: try o.int("at", in: epochRange))
        }
        controlIQ = try r.optionalObject("controlIQ").map { o throws(DecodeError) in
            Timed(
                ControlIQReading(
                    enabled: try o.bool("enabled"), activity: try o.token("activity", as: ActivityToken.self)),
                at: try o.int("at", in: epochRange))
        }
        maxBasalMilliunitsPerHour = try r.optionalObject("maxBasal").map { o throws(DecodeError) in
            Timed(try o.int("mUPerHour", in: milliunitRange), at: try o.int("at", in: epochRange))
        }
        cgmSession = try r.optionalObject("cgmSession").map { o throws(DecodeError) in
            Timed(
                CGMSessionTimes(
                    startedAt: try o.optionalInt("startedAt", in: epochRange),
                    lastCalibrationAt: try o.optionalInt("lastCalibrationAt", in: epochRange),
                    endsAt: try o.optionalInt("endsAt", in: epochRange)),
                at: try o.int("at", in: epochRange))
        }
        lastAutoCorrectionAt = try r.optionalObject("lastAutoCorrection").map { o throws(DecodeError) in
            try o.int("at", in: epochRange)
        }
        let bolus = try r.object("bolus")
        let canBolus = try bolus.bool("canBolus")
        let block = try bolus.optionalToken("blockReason", as: BolusBlockToken.self)
        // Both say the same thing; a message where they disagree is refused rather than guessed at.
        guard canBolus == (block == nil) else { throw .outOfRange(field: "payload.bolus.canBolus") }
        bolusBlock = block
        activeBolus = try bolus.optionalObject("active").map { a throws(DecodeError) in
            ActiveBolus(
                requestedMilliunits: try a.int("requestedMU", in: milliunitRange),
                deliveredMilliunits: try a.optionalInt("deliveredMU", in: milliunitRange),
                startedAt: try a.int("startedAt", in: epochRange),
                extended: try a.optionalObject("extended").map { e throws(DecodeError) in
                    ExtendedPart(
                        laterMilliunits: try e.int("laterMU", in: milliunitRange),
                        durationSeconds: try e.int("durationSec", in: WireLimits.extendedSeconds))
                })
        }
        remoteLimitMilliunits = try bolus.optionalInt("remoteLimitMU", in: milliunitRange)
        extendedOffer = try bolus.optionalObject("extended").map { o throws(DecodeError) in
            ExtendedBolusOffer(
                longestSeconds: try o.int("longestSec", in: WireLimits.extendedSeconds),
                stepMilliunits: try o.int("stepMU", in: 1...WireLimits.maxMilliunits))
        }
        unknownReviewable = try bolus.optionalBool("reviewUnknown") ?? false
        laterPart = try bolus.optionalObject("laterPart").map { l throws(DecodeError) in
            LaterPart(
                laterMilliunits: try l.int("laterMU", in: milliunitRange),
                durationSeconds: try l.int("durationSec", in: WireLimits.extendedSeconds),
                startedAt: try l.int("startedAt", in: epochRange))
        }
        var items: [AlertItem] = []
        for (index, element) in try r.array("alerts", maxCount: WireLimits.maxListCount).enumerated() {
            items.append(try AlertItem(wire: element, path: "payload.alerts[\(index)]"))
        }
        alerts = items
        noPumpScreen = try r.optionalBool("pumpScreen") == false
    }
}

private func timed<V>(_ t: Timed<V>, _ fill: (V, inout FieldWriter) -> Void) -> WireValue {
    var w = FieldWriter()
    fill(t.value, &w)
    w.set("at", t.at)
    return w.value
}

extension AlertItem {
    var wire: WireValue {
        var w = FieldWriter()
        w.set("id", id)
        w.set("title", title)
        w.set("body", body)
        w.set("severity", severity.rawValue)
        w.set("intent", intent.rawValue)
        w.set("dismissable", dismissable)
        if !actions.isEmpty { w.set("actions", strings: actions.map(\.rawValue)) }
        w.set("prefillCarbs", prefillCarbs)
        w.set("prefillFoodMU", prefillFoodMilliunits)
        return w.value
    }

    init(wire: WireValue, path: String) throws(DecodeError) {
        let r = try FieldReader(wire, path: path)
        id = try r.id("id")
        title = try r.string("title", maxLength: WireLimits.maxTitleLength)
        body = try r.string("body", maxLength: WireLimits.maxTextLength)
        severity = try r.token("severity", as: SeverityToken.self)
        intent = try r.token("intent", as: WatchIntentToken.self)
        dismissable = try r.bool("dismissable")
        actions = try r.optionalTokenArray("actions", as: AlertActionToken.self)
        prefillCarbs = try r.optionalInt("prefillCarbs", in: 0...WireLimits.maxCarbsGrams)
        prefillFoodMilliunits = try r.optionalInt("prefillFoodMU", in: WireLimits.milliunits)
    }
}
