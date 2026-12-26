import Foundation
import faBolusCore

/// What the pump's own log says of some past days, for a fill: read back from the pump for it, and kept nowhere else.
public struct FillSource: Sendable {
    public let pump: UInt32
    public let records: PumpRecords
    /// Every record that was read, those that couldn't be placed among them: the site may hold them.
    public let all: [PumpRecordID]
    /// When each bolus began, by the record of its end.
    public let begun: [PumpRecordID: Date]
    /// The records in `records`: sorted, with neither overlaps nor neighbours.
    public let ranges: [ClosedRange<UInt32>]
    /// The time of the oldest record in `records`; `nil` for none.
    public let reaches: Date?
    /// There were older ones, but when they were written isn't certain.
    public let lostTrack: Bool
    /// When the read ended.
    public let readAt: Date

    public init(
        pump: UInt32, records: PumpRecords, all: [PumpRecordID], begun: [PumpRecordID: Date],
        ranges: [ClosedRange<UInt32>], reaches: Date?, lostTrack: Bool = false, readAt: Date
    ) {
        self.pump = pump
        self.records = records
        self.all = all
        self.begun = begun
        self.ranges = ranges
        self.reaches = reaches
        self.lostTrack = lostTrack
        self.readAt = readAt
    }
}

/// What a fill would send of some past days, and what it leaves out. Insulin counted twice is the worst a fill could do,
/// so whatever else is on the site decides, and a doubt leaves out more.
public struct FillPlan: Sendable, Equatable {
    /// A stretch nothing is sent for.
    public struct LeftOut: Sendable, Equatable, Identifiable {
        public enum Reason: String, Sendable {
            /// The site has insulin, carbs or basal there that this phone didn't send.
            case otherSource
            /// It has, and what it has near the stretch's end doesn't match the pump's, so a day more is left out.
            case doesNotMatch
            /// The pump has no records from then that can be placed for certain.
            case notFromPump
            /// The rest of a basal rate that other records cut in pieces: one pump record names only one of them.
            case restOfRate
        }
        public let from: Date
        public let to: Date
        public let reason: Reason
        /// Boluses and carbs the pump has there and the site seems not to.
        public let missing: [Missing]

        public init(from: Date, to: Date, reason: Reason, missing: [Missing]) {
            self.from = from
            self.to = to
            self.reason = reason
            self.missing = missing
        }

        public var id: String { "\(from.timeIntervalSince1970) \(reason.rawValue)" }
    }

    public struct Missing: Sendable, Hashable {
        public let date: Date
        public let units: Double?
        public let grams: Double?

        public init(date: Date, units: Double?, grams: Double?) {
            self.date = date
            self.units = units
            self.grams = grams
        }
    }

    /// Oldest first.
    public let items: [UploadItem]
    public let leftOut: [LeftOut]

    public init(items: [UploadItem], leftOut: [LeftOut]) {
        self.items = items
        self.leftOut = leftOut
    }

    /// How far back it can go, which a pump's battery and the site's memory bear.
    public static let longest: TimeInterval = 30 * 86_400
    /// Records before a fill's start are read too, to compare with what the site has there and to know this phone's own.
    public static let before: TimeInterval = 86_400
    /// A basal rate is named by the record that began it, which can be older than what the site has of it.
    public static let beforeReading: TimeInterval = before + 3 * 3600
    /// Other records closer together than this belong to one source that covered the time between.
    static let sameSource: TimeInterval = 86_400
    /// How much of a source's end is compared with the pump's, and how much more is left out when they don't match.
    static let compared: TimeInterval = 86_400
    /// Around a source's records nothing is sent, and two records this close may be the same one: the clocks of two
    /// apps and a pump don't agree to the minute.
    static let margin: TimeInterval = 10 * 60
    /// A change, such as a new site, is taken for one the site has when another says the same this close.
    static let sameChange: TimeInterval = 30 * 60
    /// How much further back than `before` the site is read, for a basal rate that still ran then.
    static let longestRate: TimeInterval = 3 * 86_400

    public func count(_ kinds: Set<UploadItem.Kind>) -> Int { items.count { kinds.contains($0.kind) } }

    /// - Parameter site: all it holds from `before` before `start` on.
    /// - Parameter sent: the names of the records it accepted from this phone lately.
    /// - Parameter regular: when what the regular upload sends by itself begins.
    static func make(
        _ source: FillSource, from start: Date, site: SiteRecords, sent: Set<String>, regular: Date,
        builder: UploadBuilder
    ) -> FillPlan {
        let identity = builder.identity
        // Whatever it was called once, a dose of this phone's has the name of a record that was just read.
        let own = Set(
            source.all.flatMap { record in [.bolus, .carbs, .basal].map { identity.name(record, $0) } }
        ).union(sent)
        func isOwn(_ treatment: SiteTreatment) -> Bool { treatment.identifier.map(own.contains) ?? false }
        // Before that this phone's own records weren't read, and can't be told from another's.
        let window = start.addingTimeInterval(-before)
        let others = site.treatments.filter { $0.isDose && !isOwn($0) && $0.end >= window }.sorted { $0.date < $1.date }
        let doses = PumpDoses(source)
        let covered = coveredStretches(others, doses, from: start)

        let begun = Dictionary(
            source.begun.map { (identity.name($0.key, .bolus), $0.value) }, uniquingKeysWith: { min($0, $1) })
        let held = Dictionary(
            site.treatments.compactMap { t in t.identifier.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        // The start a record on the site has, so that a rate it holds is only ever made longer.
        let built = builder.items(
            source.records,
            coverage: .init(pump: source.pump, ranges: source.ranges, syncedAt: source.readAt), from: start)
        let runningEnd = UploadBuilder.runningEnd(syncedAt: source.readAt)
        // The regular upload may cut the same time into other pieces, each with a name of its own, now or once it has records
        // it still lacks. So a rate goes only up to where that begins, and never past the time the pump was read.
        let last = min(regular, source.readAt)
        let taken: [(name: String?, from: Date, to: Date)] =
            covered.map { (nil, $0.from, $0.to) } + [(nil, last, .distantFuture)]
            + site.treatments.filter { $0.isBasal && isOwn($0) }.map { ($0.identifier, $0.date, $0.end) }
        let readings = Times(site.readings)
        let names = Set(built.map(\.name))

        var restOfRates: [LeftOut] = []
        let items = built.compactMap { item -> UploadItem? in
            guard item.date <= source.readAt else { return nil }
            func isClear(from: Date, to: Date) -> Bool { !covered.contains { $0.from <= to && from <= $0.to } }
            switch item.kind {
            case .basal:
                let end = item.end
                let near = taken.filter { $0.to > item.date && $0.from < end && $0.name != item.name }
                let (sent, rest) = trimmed(
                    item, clearOf: near.map { ($0.from, $0.to) }, held: held[item.name], last: last)
                restOfRates += rest.map { LeftOut(from: $0.from, to: $0.to, reason: .restOfRate, missing: []) }
                return sent
            case .glucose, .backupGlucose:
                return isClear(from: item.date, to: item.date)
                    && !readings.contain(item.date, within: SentLedger.pumpCovers) ? item : nil
            case .bolus:
                guard held[item.name] == nil else { return nil }
                return isClear(from: begun[item.name] ?? .distantPast, to: item.date) ? item : nil
            case .carbs, .notice, .clock, .control, .autoBolus, .charging, .sensorChange:
                return held[item.name] == nil && isClear(from: item.date, to: item.date) ? item : nil
            case .equipment, .check, .mode, .target:
                let end = item.end
                // One still running would never be given its end: the regular upload sends only those begun since.
                if item.kind == .mode || item.kind == .target, end >= runningEnd { return nil }
                let isThere = site.treatments.contains {
                    $0.eventType == item.eventType && !($0.identifier.map(names.contains) ?? false)
                        && abs($0.date.timeIntervalSince(item.date)) <= sameChange
                }
                return held[item.name] == nil && !isThere && isClear(from: item.date, to: end) ? item : nil
            }
        }

        var leftOut = covered.compactMap { stretch -> LeftOut? in
            guard stretch.to > start, stretch.from < source.readAt else { return nil }
            let from = max(stretch.from, start), to = min(stretch.to, source.readAt)
            return LeftOut(
                from: from, to: to, reason: stretch.isInDoubt ? .doesNotMatch : .otherSource,
                missing: doses.missing(from: from, to: to, others: others) {
                    held[identity.name($0, .bolus)] != nil || held[identity.name($0, .carbs)] != nil
                })
        }
        if source.lostTrack || source.reaches.map({ $0 > start }) ?? true {
            let to = source.reaches ?? source.readAt
            if to > start { leftOut.append(LeftOut(from: start, to: to, reason: .notFromPump, missing: [])) }
        }
        return FillPlan(items: items, leftOut: (leftOut + restOfRates).sorted { $0.from < $1.from })
    }

    // MARK: Another source's days

    struct Stretch: Equatable {
        var from: Date
        var to: Date
        var isInDoubt = false
    }

    /// The stretches another source covers, with a margin.
    private static func coveredStretches(
        _ others: [SiteTreatment], _ doses: PumpDoses, from start: Date
    ) -> [Stretch] {
        let found = joined(others.map { Stretch(from: $0.date, to: $0.end) }, within: sameSource)
        // Records that line up with the pump's have the right times, so past the last of them the source had ended. Any
        // others may be off by hours, or be of someone who enters doses by hand.
        let checked = found.map { stretch in
            var stretch = stretch
            let first = others.filter { $0.date >= stretch.from && $0.date <= stretch.from + compared }
            let last = others.filter { $0.date <= stretch.to && $0.date >= stretch.to - compared }
            // Nothing goes before `start`, and another pump may have been used then.
            let startsRight = stretch.from <= start || doses.match(first), endsRight = doses.match(last)
            if !startsRight { stretch.from -= compared }
            if !endsRight { stretch.to += compared }
            stretch.isInDoubt = !startsRight || !endsRight
            stretch.from -= margin
            stretch.to += margin
            return stretch
        }
        return joined(checked, within: 0)
    }

    /// Those with less than `gap` between them as one. In the order they begin.
    private static func joined(_ stretches: [Stretch], within gap: TimeInterval) -> [Stretch] {
        stretches.sorted { $0.from < $1.from }.reduce(into: []) { joined, next in
            guard let last = joined.last, next.from.timeIntervalSince(last.to) <= gap else {
                return joined.append(next)
            }
            joined[joined.count - 1].to = max(last.to, next.to)
            joined[joined.count - 1].isInDoubt = last.isInDoubt || next.isInDoubt
        }
    }

    // MARK: Basal

    /// `item` where nothing of `taken` is. One name holds one stretch, so of several the longest goes, or the one that
    /// has what the site holds already and more. `nil` when that leaves nothing new. `rest` is the others.
    /// - Parameter last: where the fill's basal ends. The regular upload may send a rate that goes on past it later, from the
    ///   start it was sent with here to its end, so of that one only the stretch up to `last` can go.
    private static func trimmed(
        _ item: UploadItem, clearOf taken: [(Date, Date)], held: SiteTreatment?, last: Date
    ) -> (sent: UploadItem?, rest: [(from: Date, to: Date)]) {
        var free: [(from: Date, to: Date)] = [(item.date, item.end)]
        for (from, to) in taken where to > item.date && from < item.end {
            free = free.flatMap { piece in
                guard to > piece.from, from < piece.to else { return [piece] }
                return [(piece.from, from), (to, piece.to)].filter { $0.0 < $0.1 }
            }
        }
        // Shorter than this is what two clocks make of one time.
        let shortest: TimeInterval = 2
        let best: (from: Date, to: Date)?
        if let held {
            // One still running was sent again since the pump was read, and reaches further.
            best = free.first { $0.from <= held.date + shortest && held.date <= $0.to + shortest }
                .map { ($0.from, max($0.to, held.end)) }
                .flatMap { $0.from < held.date - shortest || $0.to > held.end + shortest ? $0 : nil }
        } else if item.end > last {
            best = free.first { $0.to == last }
        } else {
            best = free.max { $0.to.timeIntervalSince($0.from) < $1.to.timeIntervalSince($1.from) }
        }
        let kept = best ?? held.map { ($0.date, $0.end) }
        let rest = free.filter { piece in
            piece.to.timeIntervalSince(piece.from) >= margin
                && !(kept.map { $0.from <= piece.from + shortest && piece.to <= $0.to + shortest } ?? false)
        }
        guard let best, best.to.timeIntervalSince(best.from) >= shortest else { return (nil, rest) }
        return (best == (item.date, item.end) ? item : item.lasting(from: best.from, to: best.to), rest)
    }
}

/// The boluses and carbs of the pump's log, to compare with another source's.
private struct PumpDoses {
    private struct Bolus {
        let record: PumpRecordID
        let from: Date
        let to: Date
        let units: Double
        /// What another app may have called its amount.
        let amounts: [Double]
    }
    private var boluses: [Bolus] = []
    private let carbs: [CarbMarker]

    init(_ source: FillSource) {
        carbs = source.records.carbs
        for bolus in source.records.boluses {
            guard let record = bolus.record else { continue }
            let begun = source.begun[record] ?? bolus.date
            // The two parts of an extended bolus, which another app may hold as one.
            let parts = source.records.boluses.filter {
                $0.bolusId != nil && $0.bolusId == bolus.bolusId
                    && abs($0.date.timeIntervalSince(bolus.date)) < 10 * 3600
            }
            boluses.append(
                Bolus(
                    record: record, from: begun, to: bolus.date, units: bolus.units,
                    amounts: [
                        bolus.units, bolus.requestedUnits ?? bolus.units, parts.reduce(0) { $0 + $1.units }
                    ]))
        }
    }

    private func isSame(_ bolus: Bolus, _ other: SiteTreatment) -> Bool {
        other.date >= bolus.from - FillPlan.margin && other.date <= bolus.to + FillPlan.margin
            && bolus.amounts.contains { abs($0 - other.insulin) <= 0.05 + 0.01 * $0 }
    }

    private func isSame(_ carbs: CarbMarker, _ other: SiteTreatment) -> Bool {
        abs(other.date.timeIntervalSince(carbs.date)) <= FillPlan.margin && abs(carbs.grams - other.carbs) <= 1
    }

    /// Whether each bolus and each carb entry of `others` is the pump's too. Not when there is none to tell by.
    func match(_ others: [SiteTreatment]) -> Bool {
        let told = others.filter { $0.insulin != 0 || $0.carbs != 0 }
        return !told.isEmpty
            && told.allSatisfy { other in
                (other.insulin == 0 || boluses.contains { isSame($0, other) })
                    && (other.carbs == 0 || carbs.contains { isSame($0, other) })
            }
    }

    /// The pump's with any part between the two that aren't among `others`, apart from this phone's own on the site.
    func missing(
        from: Date, to: Date, others: [SiteTreatment], isHeld: (PumpRecordID) -> Bool
    ) -> [FillPlan.Missing] {
        let near = others.filter { $0.insulin != 0 || $0.carbs != 0 }
        let insulin = boluses.filter { bolus in
            bolus.to >= from && bolus.from <= to && !isHeld(bolus.record) && !near.contains { isSame(bolus, $0) }
        }.map { FillPlan.Missing(date: $0.to, units: $0.units, grams: nil) }
        let food = carbs.filter { entry in
            entry.date >= from && entry.date <= to && !(entry.record.map(isHeld) ?? false)
                && !near.contains { isSame(entry, $0) }
        }.map { FillPlan.Missing(date: $0.date, units: nil, grams: $0.grams) }
        return (insulin + food).sorted { $0.date < $1.date }
    }
}

extension UploadItem {
    var eventType: String? {
        if case .treatment(let treatment) = body { return treatment.eventType.rawValue }
        return nil
    }

    /// When what it says was over.
    var end: Date {
        guard case .treatment(let treatment) = body, let minutes = treatment.duration else { return date }
        return date.addingTimeInterval(minutes * 60)
    }

    func lasting(from: Date, to: Date) -> UploadItem {
        guard case .treatment(var treatment) = body else { return self }
        treatment.createdAt = from
        treatment.duration = (to.timeIntervalSince(from) / 60 * 10_000).rounded() / 10_000
        return UploadItem(name: name, kind: kind, date: from, body: .treatment(treatment))
    }
}
