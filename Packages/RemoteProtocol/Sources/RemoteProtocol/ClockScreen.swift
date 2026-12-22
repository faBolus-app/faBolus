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
        settingsStaleMinutes: Int
    ) {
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
    }
}

/// Where on the clock screen: a line of text over the time and one at the bottom, and circles beside the time (the
/// upper two), the glucose and its age (the lower two).
public enum ClockPlaceToken: String, Sendable, Hashable, CaseIterable {
    case top, topLeft, topRight, left, right, bottomLeft, bottomRight, bottom

    /// A line of text rather than a circle.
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
}
