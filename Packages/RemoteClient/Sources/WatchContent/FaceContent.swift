import Foundation
import RemoteContent
import StatusContent
import faBolusCore

/// A value the watch face can show, besides the glucose.
public enum FaceValue: String, CaseIterable, Sendable {
    case activeInsulin, reservoir, battery

    public var label: String {
        switch self {
        case .activeInsulin: return "Active insulin"
        case .reservoir: return "Reservoir"
        case .battery: return "Pump battery"
        }
    }

    /// "--" once it is past the phone's own window for it: a watch face has no room to say that it's old.
    public func text(_ snapshot: StatusSnapshot?, at now: Date) -> String {
        guard let snapshot else { return ValueText.unknown }
        switch self {
        case .activeInsulin:
            return snapshot.insulinOnBoardIfFresh(asOf: now).map { formatUnits($0) } ?? ValueText.unknown
        case .reservoir: return snapshot.reservoirText(asOf: now) ?? ValueText.unknown
        case .battery: return snapshot.batteryIfFresh(asOf: now).map { "\($0.percent)%" } ?? ValueText.unknown
        }
    }

    /// Its text without the unit, for where only a few characters fit.
    public func number(_ snapshot: StatusSnapshot?, at now: Date) -> String {
        text(snapshot, at: now).replacingOccurrences(of: " U", with: "")
    }
}

/// When the watch face is drawn: now, and at each moment a value on it turns old or goes. Drawn ahead of time, it ages by
/// itself with no update from the phone, which watchOS allows only a few dozen of a day.
public enum FaceTimeline {
    /// How far back the watch face's chart goes.
    public static let chartSeconds: TimeInterval = 3 * 3600

    public static func dates(_ snapshot: StatusSnapshot?, now: Date) -> [Date] {
        guard let snapshot else { return [now] }
        // A moment past each, so what is drawn for it is already the next thing.
        return [now] + Set(snapshot.decayCrossings(asOf: now).map { $0.addingTimeInterval(1) }).sorted()
    }

    /// The same with a reading of the watch's own to fall back on, which takes over and ages by itself too.
    /// - Parameter chart: also every few minutes, as a chart's right edge is the moment it is drawn for, until
    ///   every reading has left it: the last one drawn stays for as long as nothing new comes.
    public static func entries(_ phone: StatusSnapshot?, own: OwnReading?, now: Date, chart: Bool = false)
        -> [(Date, StatusSnapshot?)]
    {
        let alone = OwnReading.fill(nil, with: own, at: now).map { own in
            var own = own
            if let phone { own.freshness = phone.freshness }
            return own
        }
        let moving = chart ? (1...Int(chartSeconds / 600) + 1).map { now.addingTimeInterval(Double($0) * 600) } : []
        return Set(dates(phone, now: now) + dates(alone, now: now) + moving).sorted().map {
            ($0, OwnReading.fill(phone, with: own, at: $0))
        }
    }

    /// The face is due again: another reading, or anything else once a minute, as statuses come far more often.
    public static func isDue(_ next: StatusSnapshot, after last: (snapshot: StatusSnapshot, at: Date)?, now: Date)
        -> Bool
    {
        guard let last else { return true }
        // Each status places a reading a second or so apart, by the two clocks.
        let moved = abs(
            (next.glucose?.agedFrom ?? .distantPast).timeIntervalSince(last.snapshot.glucose?.agedFrom ?? .distantPast))
        if moved >= PumpState.sameReadingSlack { return true }
        guard abs(now.timeIntervalSince(last.at)) >= 60 else { return false }
        return FaceValue.allCases.contains { $0.text(next, at: now) != $0.text(last.snapshot, at: now) }
            || next.freshness != last.snapshot.freshness
    }
}
