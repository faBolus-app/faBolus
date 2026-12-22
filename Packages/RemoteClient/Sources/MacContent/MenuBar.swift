import Foundation
import StatusContent
import faBolusCore

/// A value the user can put in the menu bar.
public enum MenuBarValue: String, CaseIterable, Sendable, Codable, Identifiable {
    case glucose, trend, change, age, iob, reservoir, battery, basal, lastBolus, alerts

    public var id: String { rawValue }
    public static let defaults: [MenuBarValue] = [.glucose, .trend]

    public var label: String {
        switch self {
        case .glucose: return "Glucose"
        case .trend: return "Trend arrow"
        case .change: return "Change over 30 minutes"
        case .age: return "Age of the reading"
        case .iob: return "Active insulin"
        case .reservoir: return "Reservoir"
        case .battery: return "Pump battery"
        case .basal: return "Basal rate"
        case .lastBolus: return "Last bolus"
        case .alerts: return "Open alerts"
        }
    }

    /// Stored names that are known, each once, in order; the defaults when the user has never chosen, and at least
    /// one, so there is always something to click.
    public static func restore(_ stored: [String]?) -> [MenuBarValue] {
        var out: [MenuBarValue] = []
        for value in (stored ?? []).compactMap(MenuBarValue.init(rawValue:)) where !out.contains(value) {
            out.append(value)
        }
        return out.isEmpty ? defaults : out
    }
}

/// What the menu bar item says, piece by piece. An old value is never drawn as a current one: glucose is greyed with
/// its age and loses its color, its arrow and its change; any other value past its window is "--".
public struct MenuBarContent: Sendable, Equatable {
    public enum Tone: Sendable, Equatable {
        case plain
        /// Colored by the glucose's range. Only a current reading.
        case range(GlucoseRange)
        case old
        case alert
    }

    public struct Piece: Sendable, Equatable {
        public var text: String
        public var tone: Tone
        /// What VoiceOver says in place of the text.
        public var spoken: String
    }

    public var pieces: [Piece]
    /// The iPhone isn't there: a mark beside the values, which go on ageing by themselves.
    public var phoneMissing: Bool
    /// A bolus is going in.
    public var delivering: Bool

    public static let unknown = "--"

    public var text: String { pieces.map(\.text).joined(separator: " ") }

    public var spoken: String {
        ([delivering ? "Bolus delivering" : nil, phoneMissing ? "iPhone not connected" : nil] + pieces.map(\.spoken))
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// `ageBeside`: the age is written beside this already, so an old glucose doesn't carry it too.
    public init(
        _ values: [MenuBarValue], snapshot: StatusSnapshot?, alerts: Int, phoneConnected: Bool, delivering: Bool,
        now: Date, ageBeside: Bool = false
    ) {
        phoneMissing = !phoneConnected
        self.delivering = delivering
        pieces = values.compactMap {
            Self.piece($0, snapshot, alerts: alerts, ageShown: ageBeside || values.contains(.age), now)
        }
        // Alerts alone with none open, or an arrow alone with none reported, would leave nothing to click.
        if pieces.isEmpty { pieces = [Piece(text: "faBolus", tone: .plain, spoken: "faBolus")] }
    }

    private static func piece(
        _ value: MenuBarValue, _ snapshot: StatusSnapshot?, alerts: Int, ageShown: Bool, _ now: Date
    ) -> Piece? {
        let glucose = snapshot?.glucosePresentation(asOf: now) ?? .none
        func pump(_ name: String, _ text: String?) -> Piece {
            Piece(text: text ?? unknown, tone: text == nil ? .old : .plain, spoken: "\(name) \(text ?? "not known")")
        }
        switch value {
        case .glucose:
            switch glucose {
            case .current(let reading):
                return Piece(
                    text: number(reading), tone: .range(GlucoseRange.classify(reading.mgdl)),
                    spoken: "Glucose \(number(reading))")
            case .stale(let reading, let at):
                // Its age goes with it always, whether or not the age was chosen too.
                let age = age(at, now)
                return Piece(
                    text: ageShown ? number(reading) : "\(number(reading)) · \(age)", tone: .old,
                    spoken: "Old glucose \(number(reading)), \(age) ago")
            case .hidden, .none: return Piece(text: unknown, tone: .old, spoken: "Glucose not known")
            }
        case .trend:
            guard case .current(let reading) = glucose, let trend = reading.trend else { return nil }
            return Piece(
                text: trend.rawValue, tone: .range(GlucoseRange.classify(reading.mgdl)),
                spoken: GlucoseReport.words(trend))
        case .change:
            guard case .current = glucose, let snapshot,
                let text = LiveActivityMetrics.deltaText(snapshot.recent, unit: .mgdl, now: now)
            else { return nil }
            return Piece(text: text, tone: .plain, spoken: "Change \(text)")
        case .age:
            switch glucose {
            case .current, .stale:
                guard let at = snapshot?.glucose?.agedFrom else { return nil }
                let text = age(at, now)
                let isOld = if case .stale = glucose { true } else { false }
                return Piece(text: text, tone: isOld ? .old : .plain, spoken: "\(text) ago")
            case .hidden, .none: return nil
            }
        case .iob: return pump("Active insulin", snapshot?.insulinOnBoardIfFresh(asOf: now).map { formatUnits($0) })
        case .reservoir:
            return pump("Reservoir", snapshot?.reservoirIfFresh(asOf: now).map { "\(Int($0.rounded(.down))) U" })
        case .battery:
            return pump("Pump battery", snapshot?.batteryIfFresh(asOf: now).map { "\($0.percent)%" })
        case .basal: return pump("Basal", snapshot?.basalIfFresh(asOf: now).map(basal))
        case .lastBolus:
            // An event, not a reading: its time is part of it, so it never goes old, and says how long ago it was.
            guard let last = snapshot?.lastBolus else { return pump("Last bolus", nil) }
            let text = "\(formatUnits(last.value)) \(age(last.agedFrom, now))"
            return Piece(
                text: text, tone: .plain,
                spoken: "Last bolus \(formatUnits(last.value)), \(age(last.agedFrom, now)) ago")
        case .alerts:
            guard alerts > 0 else { return nil }
            return Piece(text: "⚠︎ \(alerts)", tone: .alert, spoken: alerts == 1 ? "1 alert" : "\(alerts) alerts")
        }
    }

    static func number(_ reading: PumpGlucose) -> String {
        switch reading.outOfRange {
        case .low: return "LOW"
        case .high: return "HIGH"
        case nil: return "\(reading.mgdl)"
        }
    }

    public static func age(_ at: Date, _ now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(at))) / 60
        if minutes < 60 { return "\(minutes) min" }
        return minutes < 24 * 60 ? "\(minutes / 60) h" : "\(minutes / (24 * 60)) d"
    }

    static func basal(_ state: BasalDeliveryState) -> String {
        switch state {
        case .active(let rate), .tempRate(let rate, _): return String(format: "%.2f U/hr", rate)
        case .suspended: return "Suspended"
        case .basalIQSuspended: return "Basal-IQ off"
        }
    }
}
