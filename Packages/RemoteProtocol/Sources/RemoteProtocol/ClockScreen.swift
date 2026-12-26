import Foundation

/// The watch app's own clock screen (time and glucose) and what the user put around them. These are drawn by the
/// remote's app; the complications other watch faces show are `ComplicationSlotToken`'s.
public struct ClockScreen: Sendable, Hashable {
    public struct Shown: Sendable, Hashable {
        public var item: ClockItemToken
        public var style: ClockStyleToken
        public init(_ item: ClockItemToken, _ style: ClockStyleToken) {
            self.item = item
            self.style = style
        }
    }

    /// The analog face: its hands and dial, whether it has a second hand, and whether the glucose is a dial of its own
    /// rather than a number.
    public struct Analog: Sendable, Hashable {
        public var hands: ClockHandsToken
        public var dial: ClockDialToken
        public var secondHand: Bool
        public var glucoseDial: Bool
        public init(hands: ClockHandsToken, dial: ClockDialToken, secondHand: Bool = false, glucoseDial: Bool = false) {
            self.hands = hands
            self.dial = dial
            self.secondHand = secondHand
            self.glucoseDial = glucoseDial
        }
    }

    /// Hands and a dial in place of the digital time. `nil` (absent on the wire) is digital.
    public var analog: Analog?
    /// Where a bolus shows while it is going, and for a while how it ended, in place of what that place usually shows.
    /// `nil` (absent on the wire) is nowhere.
    public var bolus: ClockPlaceToken?
    /// What each place shows; a place not named shows nothing.
    public var places: [ClockPlaceToken: Shown]
    /// The amount the reservoir's circle is full at, when the user gave one; else the status's `fullMU`, and with
    /// neither the reservoir has no level circle.
    public var reservoirFullMilliunits: Int?
    /// Icons and circles in one plain colour; low, empty and other warnings keep theirs.
    public var plainColors: Bool
    /// Control-IQ and the CGM session count as current while younger than this: the phone's own window for what it
    /// reads less often than the rest.
    public var settingsStaleMinutes: Int

    /// What the screen shows with no `clock` in the config: the date over the time, as before the field.
    public static let usualPlaces: [ClockPlaceToken: Shown] = [.top: Shown(.date, .value)]

    public init(
        places: [ClockPlaceToken: Shown], reservoirFullMilliunits: Int? = nil, plainColors: Bool = false,
        settingsStaleMinutes: Int, analog: Analog? = nil, bolus: ClockPlaceToken? = nil
    ) {
        self.bolus = bolus
        self.analog = analog
        self.places = places
        self.reservoirFullMilliunits = reservoirFullMilliunits
        self.plainColors = plainColors
        self.settingsStaleMinutes = settingsStaleMinutes
    }

    var wire: WireValue {
        var places = FieldWriter()
        for (place, shown) in self.places {
            var o = FieldWriter()
            o.set("show", shown.item.rawValue)
            o.set("style", shown.style.rawValue)
            places.set(place.rawValue, o.value)
        }
        var w = FieldWriter()
        w.set("places", places.value)
        w.set("reservoirFullMU", reservoirFullMilliunits)
        w.set("plainColors", plainColors ? true : nil)
        w.set("settingsMinutes", settingsStaleMinutes)
        w.set("bolus", bolus?.rawValue)
        if let analog {
            var a = FieldWriter()
            a.set("hands", analog.hands.rawValue)
            a.set("dial", analog.dial.rawValue)
            a.set("secondHand", analog.secondHand ? true : nil)
            a.set("glucoseDial", analog.glucoseDial ? true : nil)
            w.set("analog", a.value)
        }
        return w.value
    }

    init(_ r: FieldReader) throws(DecodeError) {
        let named = try r.object("places")
        var places: [ClockPlaceToken: Shown] = [:]
        for key in named.object.keys.sorted() {
            guard let place = ClockPlaceToken(rawValue: key) else {
                throw .unknownToken(field: named.path, token: key)
            }
            let o = try named.object(key)
            places[place] = Shown(
                try o.token("show", as: ClockItemToken.self), try o.token("style", as: ClockStyleToken.self))
        }
        self.places = places
        reservoirFullMilliunits = try r.optionalInt("reservoirFullMU", in: 1...WireLimits.maxMilliunits)
        plainColors = try r.optionalBool("plainColors") ?? false
        settingsStaleMinutes = try r.int("settingsMinutes", in: 0...240)
        bolus = try r.optionalToken("bolus", as: ClockPlaceToken.self)
        analog = try r.optionalObject("analog").map { a throws(DecodeError) in
            Analog(
                hands: try a.token("hands", as: ClockHandsToken.self),
                dial: try a.token("dial", as: ClockDialToken.self),
                secondHand: try a.optionalBool("secondHand") ?? false,
                glucoseDial: try a.optionalBool("glucoseDial") ?? false)
        }
    }
}

/// Where on the clock screen: a line of text over the time and one at the bottom, and circles beside the time (the
/// upper two), the glucose and its age (the lower two).
public enum ClockPlaceToken: String, Sendable, Hashable, CaseIterable {
    case top, topLeft, topRight, left, right, bottomLeft, bottomRight, bottom

    /// A line of text rather than a circle, with the digital time; an analog face has circles only.
    public var isLine: Bool { self == .top || self == .bottom }
}

/// What a place can show. The pump's come from the status; the rest the watch measures itself.
public enum ClockItemToken: String, Sendable, Hashable, CaseIterable {
    case reservoir, battery, iob, basal, controlIQ
    /// The last bolus's units, and how long ago it and the last auto-correction were.
    case lastBolus, lastBolusTime, autoCorrection
    case sensorStarted, sensorLeft, lastCalibration
    case carbRatio, isf, target
    /// The count of open alerts, and the links to the phone and the pump.
    case alerts, link
    case watchBattery, heartRate, steps, floors, activeMinutes, distance, calories, stress, respiration
    case notifications, weather, date, seconds
}

/// The screen the watch goes to once a bolus request is sent, in place of the one with the bolus button.
public enum AfterSendToken: String, Sendable, Hashable, CaseIterable {
    case clock
}

/// How a place shows it. A value that isn't current shows "--" in every style, and its circle no level.
public enum ClockStyleToken: String, Sendable, Hashable, CaseIterable {
    /// The icon in the circle.
    case icon
    /// The value in the circle, or alone on a line.
    case value
    /// Both, in the circle or on a line.
    case both
    /// Both, with no circle.
    case plain
    /// The icon alone, larger, with no circle: for one whose picture shows its level or state.
    case bareIcon
    /// The value as a line writes it, in larger text with no circle: for the analog face's top, as "MON 23".
    case line
}

/// The analog face's hands.
public enum ClockHandsToken: String, Sendable, Hashable, CaseIterable {
    case sword, baton, dauphine, leaf, slim
}

/// The analog face's hour and minute marks. `blank` has none: only the hands, the glucose and the places.
public enum ClockDialToken: String, Sendable, Hashable, CaseIterable {
    case marks, numbers, track, diver, minimal
    case blank = "none"
}
