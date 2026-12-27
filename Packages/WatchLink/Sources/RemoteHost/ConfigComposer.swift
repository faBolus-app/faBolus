import Foundation
import RemoteProtocol
import faBolusCore

/// The phone's settings that shape the watch, as the app stores them. Unknown or impossible values are
/// corrected when the config is built, so the watch always gets one it can use.
public struct WatchPreferences: Sendable, Hashable {
    /// `"carbs"` or `"units"`.
    public var bolusMode = "carbs"
    public var bolusIncrementUnits = 0.05
    public var carbIncrementGrams = 5
    public var screenOrder = ["glance", "alerts", "history", "details"]
    public var defaultScreen = "glance"
    public var detailsOrder = [
        "iob", "reservoir", "battery", "cgm", "lastBolus", "carbRatio", "isf", "target", "maxBolus", "alerts", "version"
    ]
    public var watchChartRanges = [3, 6, 12, 24]
    public var complicationSlots = ["iob", "reservoir", "battery"]
    /// The slots' labels name what they show; off (the default), the value alone.
    public var complicationLabels = false
    /// `"mgdl"` or `"mmol"`.
    public var glucoseDisplayUnit = "mgdl"
    public var glucosePlotFloor: Int?
    public var glucosePlotCeiling: Int?
    /// The small-screen override, which a watch uses ahead of the shared bounds.
    public var glucosePlotFloorSmall: Int?
    public var glucosePlotCeilingSmall: Int?
    /// `"dots"` or `"line"`.
    public var glucosePlotStyle = "dots"
    /// The calculator's correction question is answered yes for the user, so the watch doesn't ask it.
    public var autoAcceptCorrection = false
    /// The watch doesn't say when the phone can't hear it.
    public var muteOneWayNotice = false
    /// The remote makes sure of its user before each bolus request.
    public var checkWearer = false
    /// Tia mode: odd carb amounts only, an even one rounded this way. Off when `nil`.
    public var oddCarbs: OddCarbs?
    public var clock = WatchClockPreferences()
    /// The watch goes to its clock screen once a bolus is sent, rather than to the one with the bolus button.
    public var clockAfterBolus = false

    public init() {}
}

/// What the watch app's clock screen shows around the time and glucose, as the app stores it: places, items and
/// styles by their names on the wire (`ClockPlaceToken`, `ClockItemToken`, `ClockStyleToken`).
public struct WatchClockPreferences: Codable, Sendable, Hashable {
    public struct Shown: Codable, Sendable, Hashable {
        public var item: String
        public var style: String
        public init(item: String, style: String) {
            self.item = item
            self.style = style
        }
    }

    /// A place not named shows nothing. The date over the time until the user changes it.
    public var places = ["top": Shown(item: "date", style: "value")]
    /// The units the reservoir's circle is full at; `nil` takes the pump model's cartridge size, where it's known.
    public var reservoirFullUnits: Int?
    public var plainColors = false
    /// Hands and a dial in place of the digital time, by their names on the wire (`ClockHandsToken`, `ClockDialToken`).
    public var analog = false
    public var hands = "sword"
    public var dial = "marks"
    public var secondHand = false
    /// The glucose as a dial of its own on the analog face.
    public var glucoseDial = false
    /// The place that shows a bolus while one is going, by its name on the wire; `nil` is nowhere.
    public var bolusPlace: String?

    public init() {}

    /// Each field on its own, so one saved by another version of the app never resets the others.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        places = (try? c.decode([String: Shown].self, forKey: .places)) ?? places
        reservoirFullUnits = try? c.decode(Int.self, forKey: .reservoirFullUnits)
        plainColors = (try? c.decode(Bool.self, forKey: .plainColors)) ?? false
        analog = (try? c.decode(Bool.self, forKey: .analog)) ?? false
        hands = (try? c.decode(String.self, forKey: .hands)) ?? hands
        dial = (try? c.decode(String.self, forKey: .dial)) ?? dial
        secondHand = (try? c.decode(Bool.self, forKey: .secondHand)) ?? false
        glucoseDial = (try? c.decode(Bool.self, forKey: .glucoseDial)) ?? false
        bolusPlace = try? c.decode(String.self, forKey: .bolusPlace)
    }
}

public enum ConfigComposer {
    /// Whether the watch may bolus comes from the access context the phone enforces, and its staleness from
    /// the windows the phone itself uses (`PumpSession.freshness`), so neither can drift apart: one setting,
    /// both surfaces. `surface` is the remote the config is for, whose own bolus switch it carries.
    /// The clock screen goes to the Garmin watch alone: no other remote draws it, and one from before a new choice on it
    /// would refuse the whole config.
    public static func compose(
        _ p: WatchPreferences, access: AccessPolicy.AccessContext, freshness: FreshnessThresholds,
        surface: AccessPolicy.Surface = .garmin
    ) -> WatchConfig {
        let defaults = WatchPreferences()
        var order = unique(p.screenOrder.compactMap(ScreenToken.init(rawValue:)))
        if order.isEmpty { order = defaults.screenOrder.compactMap(ScreenToken.init(rawValue:)) }
        let defaultScreen = ScreenToken(rawValue: p.defaultScreen).flatMap { order.contains($0) ? $0 : nil } ?? order[0]
        var hours = unique(p.watchChartRanges.filter(WatchConfig.allowedChartHours.contains))
        if hours.isEmpty { hours = WatchConfig.allowedChartHours }
        let plot = GlucosePlotScale.resolve(
            storedFloor: p.glucosePlotFloorSmall ?? p.glucosePlotFloor,
            storedCeiling: p.glucosePlotCeilingSmall ?? p.glucosePlotCeiling)
        let step = milliunits(p.bolusIncrementUnits).map { min(10_000, max(10, $0)) } ?? 50
        return WatchConfig(
            bolusEnabled: access.bolusEnabled(from: surface), readOnly: access.remotesReadOnly,
            defaultBolusMode: BolusModeToken(rawValue: p.bolusMode) ?? .carbs, unitsStepMilliunits: step,
            carbStepGrams: min(50, max(1, p.carbIncrementGrams)), screenOrder: order, defaultScreen: defaultScreen,
            detailsOrder: unique(p.detailsOrder.compactMap(DetailToken.init(rawValue:))), chartHours: hours,
            complicationSlots: Array(
                unique(p.complicationSlots.compactMap(ComplicationSlotToken.init(rawValue:)))
                    .prefix(WatchConfig.maxComplicationSlots)),
            complicationLabels: p.complicationLabels,
            glucoseUnit: GlucoseUnitToken(rawValue: p.glucoseDisplayUnit) ?? .mgdl,
            glucoseStaleMinutes: minutes(freshness.glucoseStaleAfter, max: 60),
            iobStaleMinutes: minutes(freshness.insulinOnBoardStaleAfter, max: 60),
            therapyStaleMinutes: minutes(freshness.therapyStaleAfter, max: 240),
            pumpStatusStaleMinutes: minutes(freshness.pumpStatusStaleAfter, max: 240),
            glucoseHideDelayMinutes: hideDelayMinutes(freshness),
            glucoseIncludableMinutes: minutes(freshness.maxIncludableGlucoseAge, max: 240),
            plotFloorMgdl: plot.floor, plotCeilingMgdl: plot.ceiling,
            plotStyle: PlotStyleToken(rawValue: p.glucosePlotStyle) ?? .dots,
            autoAcceptCorrection: p.autoAcceptCorrection, muteOneWayNotice: p.muteOneWayNotice,
            oddCarbs: p.oddCarbs.flatMap { OddCarbsToken(rawValue: $0.rounding.rawValue) },
            clock: surface == .garmin ? clock(p.clock, freshness: freshness) : nil,
            afterSend: p.clockAfterBolus ? .clock : nil, checkWearer: p.checkWearer)
    }

    /// `nil` while the time is digital, the places are the usual ones and none shows a bolus, so such a config reads, and
    /// digests, as before the field.
    static func clock(_ p: WatchClockPreferences, freshness: FreshnessThresholds) -> ClockScreen? {
        var places: [ClockPlaceToken: ClockScreen.Shown] = [:]
        for (place, shown) in p.places {
            guard let place = ClockPlaceToken(rawValue: place), let item = ClockItemToken(rawValue: shown.item) else {
                continue
            }
            places[place] = .init(item, ClockStyleToken(rawValue: shown.style) ?? .both)
        }
        let bolus = p.bolusPlace.flatMap(ClockPlaceToken.init(rawValue:))
        guard p.analog || bolus != nil || places != ClockScreen.usualPlaces else { return nil }
        let analog = ClockScreen.Analog(
            hands: ClockHandsToken(rawValue: p.hands) ?? .sword, dial: ClockDialToken(rawValue: p.dial) ?? .marks,
            secondHand: p.secondHand, glucoseDial: p.glucoseDial)
        return ClockScreen(
            places: places,
            reservoirFullMilliunits: p.reservoirFullUnits.flatMap { $0 > 0 ? milliunits(Double($0)) : nil },
            plainColors: p.plainColors, settingsStaleMinutes: minutes(freshness.settingsStatusStaleAfter, max: 240),
            analog: p.analog ? analog : nil, bolus: bolus)
    }

    private static func unique<T: Hashable>(_ values: [T]) -> [T] {
        var seen = Set<T>()
        return values.filter { seen.insert($0).inserted }
    }

    /// Whole minutes, rounded down, so the watch never counts a value current for longer than the phone does.
    /// A window the phone can't use (not finite, or negative) makes every reading stale there; 0 does the same
    /// on the watch.
    static func minutes(_ window: TimeInterval, max upper: Int) -> Int {
        guard window.isFinite, window >= 0 else { return 0 }
        return min(upper, Int(window / 60))
    }

    /// How long after going stale a reading is hidden; the phone's window is the age it's hidden at.
    static func hideDelayMinutes(_ f: FreshnessThresholds) -> Int? {
        guard let hide = f.glucoseHideAfter, hide.isFinite else { return nil }
        let stale = minutes(f.glucoseStaleAfter, max: 60)
        return min(1440, max(0, Int((hide - Double(stale * 60)) / 60)))
    }
}

extension RemoteDoseRequest {
    /// A version 2 bolus request. Milliunits become units exactly, so a resend matches its ledger entry.
    public init(v2 p: BolusRequestPayload, peerId: String, surface: AccessPolicy.Surface) {
        let amount: Amount
        switch p.amount {
        case .units(let mU): amount = .units(Double(mU) / 1000)
        case .calculator(let carbs, let estimate):
            amount = .calculator(carbsGrams: Double(carbs), estimateUnits: Double(estimate) / 1000)
        case .insulinCalculator(let food, let estimate):
            amount = .calculator(food: .insulin(units: Double(food) / 1000), estimateUnits: Double(estimate) / 1000)
        }
        // The split in exact units, as the amount is, so a resend matches its ledger entry.
        let extended = p.extended.map {
            Extended(
                choice: .init(nowPercent: $0.nowPercent, duration: TimeInterval($0.durationSeconds)),
                nowUnits: Double($0.nowMilliunits) / 1000, laterUnits: Double($0.laterMilliunits) / 1000)
        }
        self.init(
            id: p.requestId, peerId: peerId, surface: surface,
            sentAt: Date(timeIntervalSince1970: TimeInterval(p.sentAt)), amount: amount, glucoseMgdl: p.glucoseMgdl,
            includeStaleGlucose: p.includeStaleGlucose, confirmed: Set(p.confirmed.map(DoseConfirmation.Kind.init)),
            declineCorrection: p.declineCorrection, extended: extended, handlesNoScreenPump: p.noScreenPump)
    }
}

extension ConfirmationToken {
    init(_ kind: DoseConfirmation.Kind) {
        switch kind {
        case .tooManyBoluses: self = .tooManyBoluses
        case .maxHourlyBolus: self = .maxHourlyBolus
        case .bolusLimitsNotChecked: self = .bolusLimitsNotChecked
        case .lowInsulin: self = .lowInsulin
        }
    }
}

extension DoseConfirmation.Kind {
    init(_ token: ConfirmationToken) {
        switch token {
        case .tooManyBoluses: self = .tooManyBoluses
        case .maxHourlyBolus: self = .maxHourlyBolus
        case .bolusLimitsNotChecked: self = .bolusLimitsNotChecked
        case .lowInsulin: self = .lowInsulin
        }
    }
}

extension BolusOutcomePayload {
    /// The watch's view of a ledger entry, an unknown outcome in `wording`'s words for the pump.
    public init(
        requestId: String, outcome: BolusOutcome, requestedUnits: Double?, sentAt: Int,
        wording: PumpWording = .ownScreen
    ) {
        let token: OutcomeToken
        var delivered: Int?
        var message: String?
        switch outcome {
        case .requested: token = .received
        case .accepted: token = .accepted
        case .delivering: token = .delivering
        case .delivered(let units):
            token = .delivered
            delivered = milliunits(units)
        case .stopped(let units, _):
            token = .stopped
            delivered = milliunits(units)
        case .refused(let reason):
            token = .refused
            message = truncated(reason, WireLimits.maxTextLength)
        case .failed(let reason):
            token = .failed
            message = truncated(reason, WireLimits.maxTextLength)
        case .unknown:
            token = .unknown
            message = wording.unknownOutcomeOnRemote
        }
        self.init(
            requestId: requestId, outcome: token, requestedMilliunits: requestedUnits.flatMap(milliunits),
            deliveredMilliunits: delivered, message: message, sentAt: sentAt)
    }

    /// Nothing was delivered, for a reason the phone gave before anything was sent.
    public static func notDelivered(
        requestId: String, reason: String, confirm: [DoseConfirmation.Kind] = [], sentAt: Int
    ) -> BolusOutcomePayload {
        BolusOutcomePayload(
            requestId: requestId, outcome: .failed, requestedMilliunits: nil, deliveredMilliunits: nil,
            message: truncated(reason, WireLimits.maxTextLength), confirm: confirm.map(ConfirmationToken.init),
            sentAt: sentAt)
    }

    /// The unknown outcome's message for a pump with its own screen.
    public static let unknownMessage = PumpWording.ownScreen.unknownOutcomeOnRemote
}
