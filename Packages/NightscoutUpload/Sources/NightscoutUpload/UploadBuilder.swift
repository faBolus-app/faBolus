import Foundation
import faBolusCore

/// The records the site should hold, from what the phone holds of the pump's. Pure: the same history gives the same
/// records, whatever order it arrived in.
public struct UploadBuilder: Sendable {
    /// How much of a pump's log the phone holds, which says whether a stretch of basal has anything missing in it.
    public struct Coverage: Sendable, Hashable {
        public let pump: UInt32
        /// The sequence numbers held: sorted, with neither overlaps nor neighbours.
        public let ranges: [ClosedRange<UInt32>]
        /// When the log was last read to its end.
        public let syncedAt: Date

        public init(pump: UInt32, ranges: [ClosedRange<UInt32>], syncedAt: Date) {
            self.pump = pump
            self.ranges = ranges
            self.syncedAt = syncedAt
        }
    }

    /// The rate running now is sent with an end this far after the last sync at most, and half of it at least.
    /// One that ends at the sync is already over when the site draws it, and the site then shows the scheduled rate
    /// as the current one. The end moves in steps of half this, so a rate that goes on isn't sent every minute.
    public static let runningLead: TimeInterval = 10 * 60

    /// Begins the name of a backup reading, which comes from no pump record. The name stays on this phone.
    static let backupPrefix = "backup-"

    let identity: RecordIdentity
    let choices: UploadChoices

    public init(identity: RecordIdentity, choices: UploadChoices) {
        self.identity = identity
        self.choices = choices
    }

    /// Every record the choices allow, oldest first.
    /// - Parameter start: the start of the window `records` was read for. Of the delivery changes before it, `records`
    ///   holds only the newest of each kind.
    /// - Parameter sentAt: the time a record the site already holds was sent with, by its name.
    func items(
        _ records: PumpRecords, coverage: Coverage?, from start: Date = .distantPast,
        arrows: ReadingArrows = ReadingArrows(), backup: BackupGlucose? = nil,
        sentAt: (String) -> Date? = { _ in nil }
    ) -> [UploadItem] {
        var items: [UploadItem] = []
        if let since = choices.since[.bolusesAndCarbs] {
            items += records.boluses.filter { $0.date >= since }.compactMap(bolus)
            items += records.carbs.filter { $0.date >= since }.compactMap(carbs)
        }
        if let since = choices.since[.basal], let coverage {
            items += basal(records.deliveryChanges, coverage: coverage, start: start, since: since, sentAt: sentAt)
        }
        if let since = choices.since[.glucose] {
            items += records.glucose.filter { $0.date >= since }.map { glucose($0, arrows.arrow(at: $0.date)) }
        }
        if let since = choices.since[.backupGlucose], choices.isOn(.glucose), let backup {
            items += backup.readings.filter { $0.date >= since }.map { reading in
                UploadItem(
                    name: "\(Self.backupPrefix)\(NightscoutTime.milliseconds(reading.date))", kind: .backupGlucose,
                    date: reading.date,
                    body: .entry(
                        NightscoutEntry(
                            mgdl: reading.mgdl, date: reading.date, trend: backup.arrows.arrow(at: reading.date),
                            fromBackup: true)))
            }
        }
        if let since = choices.since[.statusAndChanges] {
            items += records.equipmentChanges.filter { $0.date >= since }.map(equipment)
        }
        if let since = choices.since[.fingersticks] {
            items += records.markers.filter { $0.date >= since }.compactMap(check)
        }
        if let since = choices.since[.modes], let coverage {
            items += modes(records.markers, coverage: coverage, since: since)
        }
        return items.sorted { ($0.date, $0.name) < ($1.date, $1.name) }
    }

    private func treatment(
        _ record: PumpRecordID, _ kind: UploadItem.Kind, _ type: NightscoutTreatment.EventType, at date: Date,
        _ fill: (inout NightscoutTreatment) -> Void = { _ in }
    ) -> UploadItem {
        let name = identity.name(record, kind)
        var treatment = NightscoutTreatment(identifier: name, eventType: type, createdAt: date)
        fill(&treatment)
        return UploadItem(name: name, kind: kind, date: date, body: .treatment(treatment))
    }

    private func bolus(_ bolus: PumpBolus) -> UploadItem? {
        guard let record = bolus.record, let units = Self.amount(bolus.units), units > 0 else { return nil }
        return treatment(record, .bolus, .bolus, at: bolus.date) {
            $0.insulin = units
            $0.programmed = bolus.requestedUnits.flatMap(Self.amount)
            $0.automatic = bolus.detail?.automatic
            if bolus.detail?.extended == true { $0.notes = "Extended" }
        }
    }

    private func carbs(_ carbs: CarbMarker) -> UploadItem? {
        guard let record = carbs.record, let grams = Self.amount(carbs.grams), grams > 0 else { return nil }
        return treatment(record, .carbs, .carbs, at: carbs.date) { $0.carbs = grams }
    }

    private func glucose(_ reading: PumpRecords.Glucose, _ trend: GlucoseTrend?) -> UploadItem {
        UploadItem(
            name: identity.name(reading.record, .glucose), kind: .glucose, date: reading.date,
            body: .entry(NightscoutEntry(mgdl: reading.mgdl, date: reading.date, trend: trend)))
    }

    private func equipment(_ change: EquipmentChange) -> UploadItem {
        let type: NightscoutTreatment.EventType =
            switch change.kind {
            case .cartridgeFilled: .insulinChange
            case .cannulaFilled: .siteChange
            case .sensorStarted: .sensorStart
            }
        return treatment(change.record, .equipment, type, at: change.date)
    }

    private func check(_ marker: PumpMarker) -> UploadItem? {
        guard marker.kind == .fingerstick || marker.kind == .calibration, let mgdl = marker.mgdl else { return nil }
        return treatment(marker.record, .check, .bgCheck, at: marker.date) {
            $0.glucose = mgdl
            if marker.kind == .calibration { $0.notes = "CGM calibration" }
        }
    }

    /// The longest a mode is drawn for with no record of its end.
    static let longestMode: TimeInterval = 24 * 60 * 60

    /// Each time in Exercise or Sleep, named by the record that began it. Like a stretch of basal, it is sent only when
    /// the phone holds every record between its ends, and one still running is given an end that moves on.
    private func modes(_ markers: [PumpMarker], coverage: Coverage, since: Date) -> [UploadItem] {
        let changes = markers.filter { marker in
            marker.record.pump == coverage.pump && [.sleep, .exercise, .normal].contains(marker.kind)
        }
        var began: [PumpMarker] = []
        // The pump may note the mode it is already in.
        for change in changes where change.kind != (began.last?.kind ?? .normal) { began.append(change) }
        return began.enumerated().compactMap { i, start -> UploadItem? in
            guard start.kind != .normal, start.date >= since else { return nil }
            let next = i + 1 < began.count ? began[i + 1] : nil
            guard let to = next?.record.sequence ?? coverage.ranges.last?.upperBound, start.record.sequence <= to,
                coverage.ranges.contains(where: { $0.contains(start.record.sequence) && $0.contains(to) })
            else { return nil }
            let end = min(
                next?.date ?? Self.runningEnd(syncedAt: coverage.syncedAt),
                start.date.addingTimeInterval(Self.longestMode))
            let minutes = (end.timeIntervalSince(start.date) / 60 * 10_000).rounded() / 10_000
            guard minutes > 0 else { return nil }
            return treatment(start.record, .mode, start.kind == .sleep ? .sleep : .exercise, at: start.date) {
                $0.duration = minutes
            }
        }
    }

    /// Each stretch at one rate, named by the record that began it. A stretch is sent only when the phone holds every
    /// record from the one that began it to the one that ended it: history arrives newest first, so until the pages
    /// between arrive, yesterday's last rate would otherwise fill the night. Later records only shorten a stretch
    /// or begin another; none already named goes away.
    private func basal(
        _ changes: [DeliveryChange], coverage: Coverage, start: Date, since: Date, sentAt: (String) -> Date?
    ) -> [UploadItem] {
        // One with no record still ends the rate before it, but has no name to be sent under.
        let changes = changes.filter { $0.record == nil || $0.record?.pump == coverage.pump }
        // Before the window nothing between the two changes in effect at its start is known, such as a stop between a
        // rate and a resume. What is known begins at the later one, which began the stretch the window starts in.
        guard let first = changes.map(\.date).filter({ $0 < start }).max() ?? changes.map(\.date).min(),
            let newest = coverage.ranges.last
        else { return [] }
        let end = Self.runningEnd(syncedAt: coverage.syncedAt)
        // The first record of a second names a stretch that begins in it.
        var began: [Date: PumpRecordID] = [:]
        for change in changes {
            guard let record = change.record else { continue }
            began[change.date] = began[change.date].map { $0.sequence <= record.sequence ? $0 : record } ?? record
        }
        let delivered = DeliveredBasal(changes: changes, from: first, to: end)
        return delivered.steps.compactMap { step -> UploadItem? in
            guard step.end > since, let from = began[step.start], let rate = Self.amount(step.unitsPerHour) else {
                return nil
            }
            // The one running now ends with no record; what is held must then reach the newest the phone has.
            let to = step.end == end ? newest.upperBound : began[step.end]?.sequence
            guard let to, from.sequence <= to,
                coverage.ranges.contains(where: { $0.contains(from.sequence) && $0.contains(to) })
            else { return nil }
            // Turned off and on again within a stretch, the switch starts later than the site's record of it. That
            // record would be replaced by a shorter one, so it keeps the start it was sent with.
            let start = max(step.start, min(since, sentAt(identity.name(from, .basal)) ?? since))
            let minutes = (step.end.timeIntervalSince(start) / 60 * 10_000).rounded() / 10_000
            guard minutes > 0 else { return nil }
            return treatment(from, .basal, .tempBasal, at: start) {
                $0.duration = minutes
                $0.absolute = rate
                if delivered.suspensions.contains(where: { $0.lowerBound <= step.start && step.start < $0.upperBound })
                {
                    $0.reason = "Insulin stopped"
                }
            }
        }
    }

    /// The end a rate still running is sent with: a mark of the clock, so it changes only every `runningLead` / 2.
    public static func runningEnd(syncedAt: Date) -> Date {
        let step = runningLead / 2
        return Date(timeIntervalSince1970: ((syncedAt.timeIntervalSince1970 / step).rounded(.down) + 2) * step)
    }

    /// An amount to the pump's thousandths: its records hold single-precision numbers, so 2.35 reads 2.3499999046.
    /// `nil` for one that isn't a number, or is negative.
    static func amount(_ value: Double) -> Double? {
        guard value.isFinite, value >= 0 else { return nil }
        return (value * 1000).rounded() / 1000
    }
}
