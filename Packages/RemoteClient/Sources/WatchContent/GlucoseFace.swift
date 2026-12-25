import Foundation
import RemoteContent
import RemoteProtocol
import StatusContent
import faBolusCore

/// The reading as the watch draws it, on its screens and its watch face alike: in its range's color with its arrow while
/// it is current, grey without one once it is old, and "--" once it is too old to show. Its age goes with it always.
public struct GlucoseFace: Sendable, Equatable {
    public var text: String
    /// `nil` when it isn't current: no range's color is drawn for it.
    public var range: GlucoseRange?
    public var trend: GlucoseTrend?
    /// When it was measured; `nil` with nothing shown.
    public var measuredAt: Date?
    public var isOld: Bool

    public static let none = GlucoseFace(text: ValueText.unknown, range: nil, trend: nil, measuredAt: nil, isOld: false)

    public init(text: String, range: GlucoseRange?, trend: GlucoseTrend?, measuredAt: Date?, isOld: Bool) {
        self.text = text
        self.range = range
        self.trend = trend
        self.measuredAt = measuredAt
        self.isOld = isOld
    }

    public init(_ snapshot: StatusSnapshot?, at now: Date) {
        switch snapshot?.glucosePresentation(asOf: now) ?? .none {
        case .current(let reading):
            self.init(
                text: ValueText.number(reading), range: GlucoseRange.classify(reading.mgdl), trend: reading.trend,
                measuredAt: snapshot?.glucose?.agedFrom, isOld: false)
        case .stale(let reading, _):
            self.init(
                text: ValueText.number(reading), range: nil, trend: nil, measuredAt: snapshot?.glucose?.agedFrom,
                isOld: true)
        case .hidden, .none: self = .none
        }
    }

    public func age(_ now: Date) -> String? { measuredAt.map { ValueText.age($0, now) } }

    public func spoken(_ now: Date) -> String {
        guard let age = age(now) else { return "Glucose not known" }
        guard !isOld else { return "Old glucose \(text), \(age) ago" }
        return ["Glucose \(text)", trend.map(GlucoseReport.words), "\(age) ago"].compactMap { $0 }.joined(
            separator: ", ")
    }
}
