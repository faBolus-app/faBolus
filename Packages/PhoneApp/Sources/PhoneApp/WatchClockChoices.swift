import RemoteHost
import RemoteProtocol

/// The words and pictures of the watch's clock screen settings: its places, what each can show, and how.
public enum WatchClockChoices {
    public struct Group: Sendable, Identifiable {
        public let title: String
        public let items: [ClockItemToken]
        public var id: String { title }
    }

    public static let groups = [
        Group(title: "Insulin", items: [.reservoir, .iob, .basal, .lastBolus, .lastBolusTime, .autoCorrection]),
        Group(title: "Pump", items: [.battery, .controlIQ, .alerts, .link]),
        Group(title: "CGM", items: [.sensorLeft, .sensorStarted, .lastCalibration]),
        Group(title: "Bolus calculator", items: [.carbRatio, .isf, .target]),
        Group(title: "Watch", items: [.watchBattery, .date, .seconds, .notifications, .weather]),
        Group(
            title: "Activity",
            items: [
                .heartRate, .steps, .floors, .activeMinutes, .distance, .calories, .stress, .respiration
            ])
    ]

    /// Reservoir and pump battery beside the glucose, and the time since the last bolus at the bottom.
    public static let suggested: [String: WatchClockPreferences.Shown] = [
        "top": .init(item: "date", style: "value"), "left": .init(item: "reservoir", style: "both"),
        "right": .init(item: "battery", style: "both"), "bottom": .init(item: "lastBolusTime", style: "both")
    ]

    /// The amounts the reservoir's circle can be full at.
    public static let reservoirFullOptions = [100, 150, 200, 250, 300]
}

extension WatchClockPreferences {
    /// What a place shows, or `nil` for nothing (or something this app doesn't know).
    public func item(at place: ClockPlaceToken) -> ClockItemToken? {
        places[place.rawValue].flatMap { ClockItemToken(rawValue: $0.item) }
    }

    /// The style a place draws in: the one stored while it is offered there, since what a place offers changes between
    /// the digital time and the analog face.
    public func style(at place: ClockPlaceToken) -> ClockStyleToken {
        guard let item = item(at: place), let stored = places[place.rawValue] else { return .both }
        let offered = place.styles(for: item, analog: analog)
        return ClockStyleToken(rawValue: stored.style).flatMap { offered.contains($0) ? $0 : nil } ?? offered[0]
    }

    /// Puts `item` at a place in the style it has, or empties it with `nil`.
    public mutating func show(_ item: ClockItemToken?, at place: ClockPlaceToken) {
        guard let item else {
            places[place.rawValue] = nil
            return
        }
        let styles = place.styles(for: item, analog: analog)
        let kept = self.item(at: place).map { _ in self.style(at: place) }
        let style = kept.flatMap { styles.contains($0) ? $0 : nil } ?? styles[0]
        places[place.rawValue] = Shown(item: item.rawValue, style: style.rawValue)
    }

    public mutating func setStyle(_ style: ClockStyleToken, at place: ClockPlaceToken) {
        places[place.rawValue]?.style = style.rawValue
    }

    /// What a place shows, in words: its value, and a running bolus where that takes it.
    public func shownLabel(at place: ClockPlaceToken) -> String {
        let value = item(at: place)?.label
        guard bolusPlace == place.rawValue else { return value ?? "Nothing" }
        return value.map { "\($0), bolus" } ?? "Running bolus"
    }

    /// The places in use, of the ones this app knows.
    public var shownCount: Int { ClockPlaceToken.allCases.filter { item(at: $0) != nil }.count }
}

extension ClockPlaceToken {
    public func label(analog: Bool) -> String {
        switch self {
        case .top: return analog ? "Top" : "Above the time"
        case .topLeft: return "Upper left"
        case .topRight: return "Upper right"
        case .left: return analog ? "Left" : "Left of glucose"
        case .right: return analog ? "Right" : "Right of glucose"
        case .bottomLeft: return "Lower left"
        case .bottomRight: return "Lower right"
        case .bottom: return "Bottom"
        }
    }

    /// The place is a line of text: above and below the digital time. An analog face has circles only.
    public func isLine(analog: Bool) -> Bool { isLine && !analog }

    /// The styles that differ here for `item`: a line has no circle to leave out, an icon stands alone only where it or
    /// its circle says something without the value, and a day's number needs its name: over it, or beside it in one
    /// line, for which only the top of the analog face has the width.
    public func styles(for item: ClockItemToken, analog: Bool) -> [ClockStyleToken] {
        if isLine(analog: analog) { return item == .date ? [.value] : [.both, .value] }
        if item == .date { return self == .top ? [.both, .plain, .line] : [.both, .plain] }
        guard item.iconSaysSomething else { return [.both, .value, .plain] }
        return item.pictureSaysIt ? [.both, .icon, .value, .plain, .bareIcon] : [.both, .icon, .value, .plain]
    }
}

extension ClockHandsToken {
    public var label: String { rawValue.capitalized }
}

extension ClockDialToken {
    public var label: String { self == .blank ? "No tick marks" : rawValue.capitalized }
}

extension ClockStyleToken {
    public func label(line: Bool) -> String {
        switch self {
        case .icon: return "Icon in a circle"
        case .value: return line ? "Value" : "Value in a circle"
        case .both: return line ? "Icon and value" : "Icon and value in a circle"
        case .plain: return line ? "Icon and value" : "Icon and value, no circle"
        case .bareIcon: return line ? "Icon and value" : "Icon only, no circle"
        case .line: return line ? "Value" : "One line, larger"
        }
    }
}

extension ClockItemToken {
    public var label: String {
        switch self {
        case .reservoir: return "Reservoir"
        case .battery: return "Pump battery"
        case .iob: return "Active insulin"
        case .basal: return "Basal rate"
        case .controlIQ: return "Control-IQ"
        case .lastBolus: return "Last bolus"
        case .lastBolusTime: return "Time since last bolus"
        case .autoCorrection: return "Time since auto-correction"
        case .sensorStarted: return "Sensor age"
        case .sensorLeft: return "Sensor time left"
        case .lastCalibration: return "Time since calibration"
        case .carbRatio: return "Carb ratio"
        case .isf: return "Correction factor"
        case .target: return "Target glucose"
        case .alerts: return "Open alerts"
        case .link: return "Phone and pump link"
        case .watchBattery: return "Watch battery"
        case .heartRate: return "Heart rate"
        case .steps: return "Steps"
        case .floors: return "Floors climbed"
        case .activeMinutes: return "Active minutes this week"
        case .distance: return "Distance today"
        case .calories: return "Calories today"
        case .stress: return "Stress"
        case .respiration: return "Breaths per minute"
        case .notifications: return "Watch notifications"
        case .weather: return "Temperature outside"
        case .date: return "Date"
        case .seconds: return "Seconds"
        }
    }

    /// What its circle fills with, or `nil` when it has no level.
    public var level: String? {
        switch self {
        case .reservoir: return "how much is left"
        case .battery, .watchBattery: return "the charge"
        case .sensorLeft: return "the time left"
        case .steps, .floors, .activeMinutes: return "your goal on the watch"
        case .stress: return "the score out of 100"
        case .seconds: return "the minute"
        default: return nil
        }
    }

    /// Letters the watch draws in place of an icon.
    public var letters: String? {
        switch self {
        case .carbRatio: return "I:C"
        case .isf: return "ISF"
        case .target: return "Tgt"
        case .date: return "TUE"
        case .seconds: return "sec"
        default: return nil
        }
    }

    /// Its icon changes with it (suspended, asleep, linked, an alert open) or its circle has a level.
    public var iconSaysSomething: Bool {
        letters == nil && (level != nil || [.basal, .controlIQ, .alerts, .link].contains(self))
    }

    /// Its picture alone shows its level or state, with no circle around it.
    public var pictureSaysIt: Bool {
        [.reservoir, .battery, .watchBattery, .basal, .controlIQ, .alerts, .link].contains(self)
    }

    public var symbol: String {
        switch self {
        case .reservoir: return "cross.vial.fill"
        case .battery: return "battery.75"
        case .iob: return "drop.fill"
        case .basal: return "waveform.path.ecg"
        case .controlIQ: return "checkmark.diamond"
        case .lastBolus: return "syringe"
        case .lastBolusTime: return "clock"
        case .autoCorrection: return "clock.arrow.circlepath"
        case .sensorStarted, .sensorLeft: return "sensor.fill"
        case .lastCalibration: return "drop.triangle"
        case .carbRatio: return "fork.knife"
        case .isf: return "arrow.down.right.circle"
        case .target: return "target"
        case .alerts: return "bell"
        case .link: return "link"
        case .watchBattery: return "applewatch"
        case .heartRate: return "heart.fill"
        case .steps: return "shoeprints.fill"
        case .floors: return "stairs"
        case .activeMinutes: return "stopwatch"
        case .distance: return "location"
        case .calories: return "flame"
        case .stress: return "waveform.path"
        case .respiration: return "wind"
        case .notifications: return "message"
        case .weather: return "cloud"
        case .date: return "calendar"
        case .seconds: return "timer"
        }
    }

    /// An example for the preview: as short as a circle shows it, as a line writes it, and a level.
    public var example: (short: String, line: String, level: Double?) {
        switch self {
        case .reservoir: return ("143", "143 U", 0.7)
        case .battery: return ("72%", "72%", 0.72)
        case .iob: return ("1.25", "1.25 U", nil)
        case .basal: return ("0.85", "0.85 U/hr", nil)
        case .controlIQ: return ("On", "Control-IQ on", nil)
        case .lastBolus: return ("3.20", "3.20 U", nil)
        case .lastBolusTime: return ("1h30", "1h 30m ago", nil)
        case .autoCorrection: return ("45m", "45 min ago", nil)
        case .sensorStarted: return ("3d", "3d ago", nil)
        case .sensorLeft: return ("7d", "7 days left", 0.7)
        case .lastCalibration: return ("5h00", "5h ago", nil)
        case .carbRatio: return ("7.5", "7.5 g/U", nil)
        case .isf: return ("40", "40 mg/dL/U", nil)
        case .target: return ("110", "110 mg/dL", nil)
        case .alerts: return ("0", "No alerts", nil)
        case .link: return ("OK", "Pump connected", nil)
        case .watchBattery: return ("64%", "64%", 0.64)
        case .heartRate: return ("68", "68 bpm", nil)
        case .steps: return ("5210", "5210 steps", 0.6)
        case .floors: return ("4", "4 floors", 0.4)
        case .activeMinutes: return ("90", "90 min", 0.6)
        case .distance: return ("2.4", "2.4 mi", nil)
        case .calories: return ("1450", "1450 kcal", nil)
        case .stress: return ("28", "28 stress", 0.28)
        case .respiration: return ("14", "14 breaths/min", nil)
        case .notifications: return ("2", "2 messages", nil)
        case .weather: return ("70°", "70°F", nil)
        case .date: return ("22", "TUE 22", nil)
        case .seconds: return ("35", "35 s", 0.58)
        }
    }
}
