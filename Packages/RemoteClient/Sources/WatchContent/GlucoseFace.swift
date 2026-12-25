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
    /// Who it came from, when not the phone.
    public var source: String?

    public static let none = GlucoseFace(text: ValueText.unknown, range: nil, trend: nil, measuredAt: nil, isOld: false)

    public init(
        text: String, range: GlucoseRange?, trend: GlucoseTrend?, measuredAt: Date?, isOld: Bool, source: String? = nil
    ) {
        self.text = text
        self.range = range
        self.trend = trend
        self.measuredAt = measuredAt
        self.isOld = isOld
        self.source = source
    }

    public init(_ snapshot: StatusSnapshot?, at now: Date) {
        let source = snapshot?.glucoseSourceName
        switch snapshot?.glucosePresentation(asOf: now) ?? .none {
        case .current(let reading):
            self.init(
                text: ValueText.number(reading), range: GlucoseRange.classify(reading.mgdl), trend: reading.trend,
                measuredAt: snapshot?.glucose?.agedFrom, isOld: false, source: source)
        case .stale(let reading, _):
            self.init(
                text: ValueText.number(reading), range: nil, trend: nil, measuredAt: snapshot?.glucose?.agedFrom,
                isOld: true, source: source)
        case .hidden, .none: self = .none
        }
    }

    public func age(_ now: Date) -> String? { measuredAt.map { ValueText.age($0, now) } }

    /// "3 min", or "Dexcom · 3 min".
    public func ageAndSource(_ now: Date) -> String? {
        age(now).map { age in source.map { "\($0) · \(age)" } ?? age }
    }

    public func spoken(_ now: Date) -> String {
        guard let age = age(now) else { return "Glucose not known" }
        let from = source.map { "from \($0)" }
        let parts = isOld ? ["Old glucose \(text)"] : ["Glucose \(text)", trend.map(GlucoseReport.words)]
        return (parts + ["\(age) ago", from]).compactMap { $0 }.joined(separator: ", ")
    }
}
