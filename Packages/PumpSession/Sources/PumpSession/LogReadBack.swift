import Foundation
import TandemMessages
import faBolusCore

/// A read of the pump's log back to a date, which goes on across connections and launches.
public struct LogReadBack: Codable, Equatable, Sendable {
    public struct Done: Codable, Equatable, Sendable {
        /// The pump's clock and the phone's, read together once the newest record was in.
        var pumpTime: UInt32
        var phoneTime: Date
        /// Nothing the pump wrote before that is missing at the end.
        var hasNewest: Bool

        init(clock: PumpClockAnchor, hasNewest: Bool) {
            self.hasNewest = hasNewest
            pumpTime = clock.pumpTime
            phoneTime = clock.phoneTime
        }
        var clock: PumpClockAnchor { PumpClockAnchor(pumpTime: pumpTime, phoneTime: phoneTime) }
    }

    let to: Date
    var log = WholeLogRead()
    /// How far the records received so far say the pump's clock was moved, in all.
    var movedBySeconds = 0
    /// Nothing before this record is wanted: it is from before `to`.
    var floor: UInt32?
    /// How far back the read has come, about.
    var reached: Date?
    var done: Done?

    init(to date: Date) { to = date }

    var isReading: Bool { done == nil }

    /// Takes note of a page's records. Read newest first, all that the clock was moved after them is known by now, but for
    /// records the pump didn't send: `PumpReadBack` looks at those.
    mutating func passed(_ events: [any HistoryLogEvent], in page: ClosedRange<UInt32>, anchor: PumpClockAnchor) {
        for event in events where !log.received.contains(event.sequenceNum) {
            movedBySeconds += HistoryProjection.clockMove(event) ?? 0
        }
        guard let oldest = events.min(by: { $0.sequenceNum < $1.sequenceNum }) else { return }
        let date = anchor.date(forPumpTime: oldest.pumpTimeSec).addingTimeInterval(TimeInterval(movedBySeconds))
        if reached.map({ date < $0 }) ?? true { reached = date }
        // The clock can be set by two records, of the time and of the date: between them the sum is a day off.
        if date < to, !events.contains(where: HistoryProjection.isClockChange) {
            floor = max(floor ?? 0, page.lowerBound)
        }
    }
}

public enum LogReadBackStatus: Equatable, Sendable {
    /// `reached`: how far back it is, about.
    case reading(reached: Date?, waitsForBattery: Bool)
    /// Everything the pump would send is kept. `clock` places its records. `hasNewest`: its newest is among them.
    case done(pump: UInt32, clock: PumpClockAnchor, hasNewest: Bool)
}

/// What a read back to a date says, each record placed at its real time however often the pump's clock was set since. It
/// goes back only as far as the times can be trusted.
public struct PumpReadBack: Sendable {
    public private(set) var records = PumpRecords()
    /// Every record read, trusted or not.
    public private(set) var all: [PumpRecordID] = []
    /// When each bolus was first mentioned, by the record of its end.
    public private(set) var begun: [PumpRecordID: Date] = [:]
    /// The records in `records`: sorted, with neither overlaps nor neighbours.
    public private(set) var ranges: [ClosedRange<UInt32>] = []
    /// The time of the oldest trusted record.
    public private(set) var reaches: Date?
    /// Older records were read, but when they were written isn't certain.
    public private(set) var lostTrack = false

    /// Two records in a row further apart than this: the pump was off, or its clock jumped.
    static let longestSilence: TimeInterval = 6 * 3600
    /// Records missing between two this close can't hide more than a small change of the clock.
    static let smallHole: TimeInterval = 10 * 60
    /// How much earlier than the record before it one may be.
    static let slack: TimeInterval = 2 * 60
    /// An extended bolus can run for 8 hours.
    static let longestBolus: TimeInterval = 10 * 3600
    /// The largest bolus takes a pump about 17 minutes.
    static let longestNow: TimeInterval = 20 * 60

    /// - Parameter raw: the records as the pump sent them, in any order.
    /// - Parameter clock: the pump's clock, read after the newest of them was written.
    /// - Parameter hasNewest: whether the pump's newest record then is among them.
    /// - Parameter kept: what faBolus kept of its own boluses.
    public init(
        _ raw: [[UInt8]], pump: UInt32, clock: PumpClockAnchor, hasNewest: Bool, kept: [BolusDetail] = []
    ) {
        var bySequence: [UInt32: (event: any HistoryLogEvent, raw: [UInt8])] = [:]
        for (event, bytes) in zip(HistoryProjection.events(raw), raw) {
            bySequence[event.sequenceNum] = (event, bytes)
        }
        let newestFirst = bySequence.sorted { $0.key > $1.key }.map(\.value)
        all = newestFirst.map {
            PumpRecordID(pump: pump, sequence: $0.event.sequenceNum, pumpTime: $0.event.pumpTimeSec)
        }

        // Runs of records under one setting of the pump's clock, newest first.
        var runs: [(offset: TimeInterval, records: [[UInt8]])] = []
        var placed: [(event: any HistoryLogEvent, date: Date)] = []
        // How far the clock was moved after the record looked at.
        var moved: TimeInterval = 0
        // What may have been added to the clock when a record of it being set was written. The time and the date have a record
        // each, so those in a row are looked at together.
        var settings: [TimeInterval] = []
        for (i, (event, bytes)) in newestFirst.enumerated() {
            let newer = placed.last, newerDate = newer?.date ?? clock.phoneTime
            let isNext = newer.map { event.sequenceNum + 1 == $0.event.sequenceNum } ?? hasNewest
            let near =
                newerDate.addingTimeInterval(
                    -(isNext ? Self.longestSilence : Self.smallHole))...newerDate.addingTimeInterval(Self.slack)
            let written = clock.date(forPumpTime: event.pumpTimeSec)
            var offset = moved
            if let move = HistoryProjection.clockMove(event).map(TimeInterval.init) {
                if settings.isEmpty {
                    settings = newestFirst[i...].lazy.map { HistoryProjection.clockMove($0.event) }
                        .prefix { $0 != nil }
                        .reduce(into: [moved]) { $0.append(($0.last ?? 0) + TimeInterval($1 ?? 0)) }
                }
                moved += move
                // Whether the pump writes one by the old clock or the new isn't known: the latest time that fits is right.
                let fitting = settings.filter { near.contains(written.addingTimeInterval($0)) }.max()
                offset = fitting ?? offset
            } else {
                settings = []
            }
            let date = written.addingTimeInterval(offset)
            guard near.contains(date) else {
                lostTrack = true
                break
            }
            placed.append((event, date))
            if runs.last?.offset == offset {
                runs[runs.count - 1].records.append(bytes)
            } else {
                runs.append((offset, [bytes]))
            }
        }
        reaches = placed.last?.date
        ranges = HistoryCoverage(ranges: placed.map { $0.event.sequenceNum...$0.event.sequenceNum }).ranges
        take(runs.reversed(), pump: pump, clock: clock, kept: kept)
        noteBeginnings(placed.reversed())
    }

    private mutating func take(
        _ runs: [(offset: TimeInterval, records: [[UInt8]])], pump: UInt32, clock: PumpClockAnchor, kept: [BolusDetail]
    ) {
        let batches = runs.map { run in
            HistoryProjection.batch(
                Array(run.records.reversed()),
                anchor: PumpClockAnchor(
                    pumpTime: clock.pumpTime, phoneTime: clock.phoneTime.addingTimeInterval(run.offset)),
                now: clock.phoneTime, pump: pump)
        }
        var details: [Int: BolusDetail] = [:]
        // Another pump may have given a bolus the same number.
        let kept = kept.filter { $0.phoneCalculation?.pump == pump }.map {
            BolusDetail(bolusId: $0.bolusId, phoneCalculation: $0.phoneCalculation)
        }
        for detail in batches.flatMap(\.bolusDetails) + kept {
            details[detail.bolusId] = details[detail.bolusId]?.merging(detail) ?? detail
        }
        func sorted<Value>(_ values: [Value], _ key: (Value) -> (Date, UInt32)) -> [Value] {
            values.sorted { key($0) < key($1) }
        }
        records = PumpRecords(
            glucose: sorted(
                batches.flatMap(\.glucose).compactMap { reading in
                    reading.record.map { .init(date: reading.date, mgdl: reading.mgdl, record: $0) }
                }
            ) { ($0.date, $0.record.sequence) },
            boluses: sorted(
                batches.flatMap(\.boluses).map {
                    PumpBolus(
                        date: $0.date, units: $0.units, bolusId: $0.bolusId,
                        detail: $0.bolusId.flatMap { details[$0] }, requestedUnits: $0.requestedUnits, record: $0.record
                    )
                }
            ) { ($0.date, $0.record?.sequence ?? 0) },
            carbs: sorted(batches.flatMap(\.carbs)) { ($0.date, $0.record?.sequence ?? 0) },
            deliveryChanges: sorted(batches.flatMap(\.deliveryChanges)) { ($0.date, $0.record?.sequence ?? 0) },
            equipmentChanges: sorted(batches.flatMap(\.equipmentChanges)) { ($0.date, $0.record.sequence) },
            markers: sorted(batches.flatMap(\.markers)) { ($0.date, $0.record.sequence) },
            notices: sorted(batches.flatMap(\.notices)) { ($0.date, $0.record.sequence) })
    }

    private mutating func noteBeginnings(_ placed: [(event: any HistoryLogEvent, date: Date)]) {
        // The pump's numbers for boluses come round again, so one from long before is another bolus.
        var first: [Int: (date: Date, sequence: UInt32)] = [:]
        var starts: [UInt32: Date] = [:]
        for (event, date) in placed {
            guard let id = HistoryProjection.bolusId(of: event) else { continue }
            if first[id].map({ date.timeIntervalSince($0.date) > Self.longestBolus }) ?? true {
                first[id] = (date, event.sequenceNum)
            }
            if let first = first[id], first.sequence != event.sequenceNum { starts[event.sequenceNum] = first.date }
        }
        for bolus in records.boluses {
            guard let record = bolus.record else { continue }
            // With no record of its start, as early as it can have been.
            let longest = bolus.detail?.extended == true ? Self.longestBolus : Self.longestNow
            begun[record] = min(starts[record.sequence] ?? bolus.date.addingTimeInterval(-longest), bolus.date)
        }
    }
}
