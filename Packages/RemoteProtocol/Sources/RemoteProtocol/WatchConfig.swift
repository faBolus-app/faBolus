import CryptoKit
import Foundation

/// The watch's preferences, set on the phone. Sent in full when the watch connects, on any change, and
/// whenever the watch reports a revision other than the phone's (which also covers a watch that lost its
/// storage).
///
/// The revision is a digest of the content, not a counter: two configs are the same exactly when their
/// revisions are, so a reinstall on either side can't make an older config look newer.
public struct WatchConfig: Sendable, Hashable {
    /// Bolusing from this watch is turned on. The phone refuses a dose when it's off whatever the watch
    /// shows; this only hides the button.
    public var bolusEnabled: Bool
    /// Remotes are read-only.
    public var readOnly: Bool
    public var defaultBolusMode: BolusModeToken
    /// The step when dialing units, milliunits.
    public var unitsStepMilliunits: Int
    /// The step when dialing carbs, grams.
    public var carbStepGrams: Int
    /// The calculator's correction question is answered yes for the user: the watch doesn't ask whether to
    /// add a correction or reduce the dose, and doses with it, as the phone does with the same setting. Absent
    /// on the wire means off, so a watch that predates the field still asks.
    public var autoAcceptCorrection: Bool
    /// The watch doesn't say when the phone can't hear it, nor hold its bolus button for it. Absent on the
    /// wire means off, so the notice shows.
    public var muteOneWayNotice: Bool
    /// The remote makes sure of its user before each bolus request: an Apple Watch asks for its passcode unless it has stayed
    /// on the wrist since it was entered. Absent on the wire means off. It guards the remote, not the phone, which judges
    /// every request the same either way.
    public var checkWearer: Bool
    /// Tia mode: the watch dials only odd carb amounts (or none), an even one rounded this way. `nil` (absent
    /// on the wire) is off. The phone refuses an even amount whatever the watch dialed.
    public var oddCarbs: OddCarbsToken?
    /// Where the watch goes once a bolus is sent: its clock screen, while that is one of its screens and has a
    /// place for the bolus. `nil` (absent on the wire) is the screen with the bolus button.
    public var afterSend: AfterSendToken?
    public var screenOrder: [ScreenToken]
    public var defaultScreen: ScreenToken
    public var detailsOrder: [DetailToken]
    /// The history ranges the chart cycles through, hours.
    public var chartHours: [Int]
    public var complicationSlots: [ComplicationSlotToken]
    /// The slots' labels name what they show ("IOB 1.25"); off (the default), the value alone ("1.25 U").
    public var complicationLabels: Bool
    public var glucoseUnit: GlucoseUnitToken
    /// Glucose older than this is shown marked as stale; 0 marks every reading.
    public var glucoseStaleMinutes: Int
    /// IOB, and the calculator's settings, count as current while younger than these: the phone's own windows.
    /// 0 counts nothing as current, as the phone does with a window it can't use.
    public var iobStaleMinutes: Int
    public var therapyStaleMinutes: Int
    /// The pump's status values (reservoir, battery, basal) are shown marked once older than this.
    public var pumpStatusStaleMinutes: Int
    /// How long after going stale the value is hidden; `nil` never hides it.
    public var glucoseHideDelayMinutes: Int?
    /// A stale reading younger than this may be included in a correction when the user chooses to; an older
    /// one can't be (the phone's `maxIncludableGlucoseAge`).
    public var glucoseIncludableMinutes: Int
    /// The chart's y-axis, mg/dL, already resolved for a small screen.
    public var plotFloorMgdl: Int
    public var plotCeilingMgdl: Int
    /// Dots or a line. Absent on the wire means dots.
    public var plotStyle: PlotStyleToken
    /// What the clock screen shows around the time and glucose. `nil` (absent on the wire) is the date alone.
    public var clock: ClockScreen?

    public static let allowedChartHours = [3, 6, 12, 24]
    public static let maxComplicationSlots = 3

    public init(
        bolusEnabled: Bool, readOnly: Bool, defaultBolusMode: BolusModeToken, unitsStepMilliunits: Int,
        carbStepGrams: Int, screenOrder: [ScreenToken], defaultScreen: ScreenToken, detailsOrder: [DetailToken],
        chartHours: [Int], complicationSlots: [ComplicationSlotToken],
        complicationLabels: Bool, glucoseUnit: GlucoseUnitToken, glucoseStaleMinutes: Int,
        iobStaleMinutes: Int, therapyStaleMinutes: Int, pumpStatusStaleMinutes: Int,
        glucoseHideDelayMinutes: Int?, glucoseIncludableMinutes: Int,
        plotFloorMgdl: Int, plotCeilingMgdl: Int, plotStyle: PlotStyleToken = .dots,
        autoAcceptCorrection: Bool = false, muteOneWayNotice: Bool = false, oddCarbs: OddCarbsToken? = nil,
        clock: ClockScreen? = nil, afterSend: AfterSendToken? = nil, checkWearer: Bool = false
    ) {
        self.checkWearer = checkWearer
        self.afterSend = afterSend
        self.bolusEnabled = bolusEnabled
        self.readOnly = readOnly
        self.defaultBolusMode = defaultBolusMode
        self.unitsStepMilliunits = unitsStepMilliunits
        self.carbStepGrams = carbStepGrams
        self.screenOrder = screenOrder
        self.defaultScreen = defaultScreen
        self.detailsOrder = detailsOrder
        self.chartHours = chartHours
        self.complicationSlots = complicationSlots
        self.complicationLabels = complicationLabels
        self.glucoseUnit = glucoseUnit
        self.glucoseStaleMinutes = glucoseStaleMinutes
        self.iobStaleMinutes = iobStaleMinutes
        self.therapyStaleMinutes = therapyStaleMinutes
        self.pumpStatusStaleMinutes = pumpStatusStaleMinutes
        self.glucoseHideDelayMinutes = glucoseHideDelayMinutes
        self.glucoseIncludableMinutes = glucoseIncludableMinutes
        self.plotFloorMgdl = plotFloorMgdl
        self.plotCeilingMgdl = plotCeilingMgdl
        self.plotStyle = plotStyle
        self.autoAcceptCorrection = autoAcceptCorrection
        self.muteOneWayNotice = muteOneWayNotice
        self.oddCarbs = oddCarbs
        self.clock = clock
    }

    /// Sixteen hex digits of the SHA-256 of the content's canonical JSON.
    public var revision: String {
        let digest = SHA256.hash(data: Data(contentWire.canonicalJSON.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Everything but the revision.
    var contentWire: WireValue {
        var w = FieldWriter()
        var bolus = FieldWriter()
        bolus.set("enabled", bolusEnabled)
        bolus.set("readOnly", readOnly)
        bolus.set("defaultMode", defaultBolusMode.rawValue)
        bolus.set("unitsStepMU", unitsStepMilliunits)
        bolus.set("carbStepG", carbStepGrams)
        // Written only when on, so a config with it off reads, and digests, exactly as one from a phone that
        // predates the field.
        bolus.set("autoAcceptCorrection", autoAcceptCorrection ? true : nil)
        bolus.set("muteOneWayNotice", muteOneWayNotice ? true : nil)
        bolus.set("checkWearer", checkWearer ? true : nil)
        // Written only when on, for the same reason.
        bolus.set("oddCarbs", oddCarbs?.rawValue)
        bolus.set("afterSend", afterSend?.rawValue)
        w.set("bolus", bolus.value)
        var screens = FieldWriter()
        screens.set("order", strings: screenOrder.map(\.rawValue))
        screens.set("default", defaultScreen.rawValue)
        w.set("screens", screens.value)
        // `details` keeps the rows every remote reads. The whole list goes beside it, which an earlier remote ignores,
        // and only when it isn't what that remote shows anyway, so such a config reads, and digests, as before.
        let details = detailsOrder.filter { !DetailToken.alwaysShownBefore.contains($0) }
        w.set("details", strings: details.map(\.rawValue))
        if detailsOrder != details + DetailToken.alwaysShownBefore {
            w.set("detailRows", strings: detailsOrder.map(\.rawValue))
        }
        w.set("chartHours", ints: chartHours)
        var complication = FieldWriter()
        complication.set("slots", strings: complicationSlots.map(\.rawValue))
        complication.set("labels", complicationLabels)
        w.set("complication", complication.value)
        var glucose = FieldWriter()
        glucose.set("unit", glucoseUnit.rawValue)
        glucose.set("staleMinutes", glucoseStaleMinutes)
        glucose.set("hideDelayMinutes", glucoseHideDelayMinutes)
        glucose.set("includableMinutes", glucoseIncludableMinutes)
        glucose.set("plotFloor", plotFloorMgdl)
        glucose.set("plotCeiling", plotCeilingMgdl)
        // Written only when it isn't the default, so a config with dots reads, and digests, exactly as one from
        // a phone that predates the field.
        glucose.set("plotStyle", plotStyle == .dots ? nil : plotStyle.rawValue)
        w.set("glucose", glucose.value)
        var freshness = FieldWriter()
        freshness.set("iobMinutes", iobStaleMinutes)
        freshness.set("therapyMinutes", therapyStaleMinutes)
        freshness.set("pumpStatusMinutes", pumpStatusStaleMinutes)
        w.set("freshness", freshness.value)
        // Absent while the screen is as it was before the field, which an earlier remote ignores.
        w.set("clock", clock?.wire)
        return w.value
    }

    var wire: WireValue {
        guard case .object(var o) = contentWire else { return contentWire }
        o["revision"] = .string(revision)
        return .object(o)
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        let bolus = try r.object("bolus")
        bolusEnabled = try bolus.bool("enabled")
        readOnly = try bolus.bool("readOnly")
        defaultBolusMode = try bolus.token("defaultMode", as: BolusModeToken.self)
        unitsStepMilliunits = try bolus.int("unitsStepMU", in: 10...10_000)
        carbStepGrams = try bolus.int("carbStepG", in: 1...50)
        autoAcceptCorrection = try bolus.optionalBool("autoAcceptCorrection") ?? false
        muteOneWayNotice = try bolus.optionalBool("muteOneWayNotice") ?? false
        checkWearer = try bolus.optionalBool("checkWearer") ?? false
        oddCarbs = try bolus.optionalToken("oddCarbs", as: OddCarbsToken.self)
        afterSend = try bolus.optionalToken("afterSend", as: AfterSendToken.self)
        let screens = try r.object("screens")
        screenOrder = try Self.tokens(screens, "order", as: ScreenToken.self)
        defaultScreen = try screens.token("default", as: ScreenToken.self)
        guard screenOrder.contains(defaultScreen) else { throw .outOfRange(field: "payload.screens.default") }
        let details = try Self.tokens(r, "details", as: DetailToken.self)
        if let late = details.first(where: DetailToken.alwaysShownBefore.contains) {
            throw .unknownToken(field: "payload.details", token: late.rawValue)
        }
        detailsOrder =
            r.has("detailRows")
            ? try Self.tokens(r, "detailRows", as: DetailToken.self) : details + DetailToken.alwaysShownBefore
        // The revision is worked out from `detailRows` alone, so it wouldn't show the two lists disagreeing.
        guard details == detailsOrder.filter({ !DetailToken.alwaysShownBefore.contains($0) }) else {
            throw .outOfRange(field: "payload.detailRows")
        }
        chartHours = try r.intArray("chartHours", maxCount: Self.allowedChartHours.count, in: 1...24)
        guard !chartHours.isEmpty, chartHours.allSatisfy(Self.allowedChartHours.contains),
            Set(chartHours).count == chartHours.count
        else { throw .outOfRange(field: "payload.chartHours") }
        let complication = try r.object("complication")
        complicationSlots = try Self.tokens(complication, "slots", as: ComplicationSlotToken.self)
        complicationLabels = try complication.bool("labels")
        guard complicationSlots.count <= Self.maxComplicationSlots else {
            throw .tooLong(field: "payload.complication.slots")
        }
        let glucose = try r.object("glucose")
        glucoseUnit = try glucose.token("unit", as: GlucoseUnitToken.self)
        glucoseStaleMinutes = try glucose.int("staleMinutes", in: 0...60)
        glucoseHideDelayMinutes = try glucose.optionalInt("hideDelayMinutes", in: 0...1440)
        glucoseIncludableMinutes = try glucose.int("includableMinutes", in: 0...240)
        plotFloorMgdl = try glucose.int("plotFloor", in: 0...400)
        plotCeilingMgdl = try glucose.int("plotCeiling", in: 100...600)
        guard plotFloorMgdl < plotCeilingMgdl else { throw .outOfRange(field: "payload.glucose.plotFloor") }
        plotStyle = try glucose.optionalToken("plotStyle", as: PlotStyleToken.self) ?? .dots
        let freshness = try r.object("freshness")
        iobStaleMinutes = try freshness.int("iobMinutes", in: 0...60)
        therapyStaleMinutes = try freshness.int("therapyMinutes", in: 0...240)
        pumpStatusStaleMinutes = try freshness.int("pumpStatusMinutes", in: 0...240)
        clock = try r.optionalObject("clock").map { c throws(DecodeError) in try ClockScreen(c) }
        // A revision that doesn't match the content is a corrupt message, not a config to adopt.
        let sent = try r.id("revision")
        guard sent == revision else { throw .outOfRange(field: "payload.revision") }
    }

    private static func tokens<T: RawRepresentable & Hashable>(_ r: FieldReader, _ key: String, as: T.Type)
        throws(DecodeError) -> [T] where T.RawValue == String
    {
        var out: [T] = []
        for s in try r.stringArray(key, maxCount: WireLimits.maxListCount) {
            guard let t = T(rawValue: s) else { throw .unknownToken(field: "\(r.path).\(key)", token: s) }
            guard !out.contains(t) else { throw .outOfRange(field: "\(r.path).\(key)") }
            out.append(t)
        }
        return out
    }
}
