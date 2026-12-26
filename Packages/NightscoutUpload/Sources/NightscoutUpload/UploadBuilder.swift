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
    /// - Parameter sentWhole: whether the site holds a record with all that can be added to it (`UploadItem.isWhole`).
    /// - Parameter sentAt: the time a record the site already holds was sent with, by its name.
    func items(
        _ records: PumpRecords, coverage: Coverage?, from start: Date = .distantPast,
        arrows: ReadingArrows = ReadingArrows(), backup: BackupGlucose? = nil,
        sentAt: (String) -> Date? = { _ in nil }, sentWhole: (String) -> Bool = { _ in false }
    ) -> [UploadItem] {
        var items: [UploadItem] = []
        if let since = choices.since[.bolusesAndCarbs] {
            items += records.boluses.filter { $0.date >= since }.compactMap { bolus($0, sentWhole) }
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
            items += records.markers.filter { $0.date >= since }.compactMap(clockSet)
            items += records.markers.filter { $0.date >= since }.compactMap(charging)
        }
        if let since = choices.since[.notices] {
            let own = records.notices.filter { $0.kind != .cgmAlert }
            items += notices(own, coverage: coverage, since: since, sentWhole: sentWhole)
        }
        if let since = choices.since[.cgmAlerts] {
            let cgm = records.notices.filter { $0.kind == .cgmAlert }
            items += notices(cgm, coverage: coverage, since: since, sentWhole: sentWhole)
        }
        if let since = choices.since[.fingersticks] {
            items += records.markers.filter { $0.date >= since }.compactMap { check($0, records.boluses) }
        }
        if let since = choices.since[.modes], let coverage {
            items += modes(records.markers, coverage: coverage, since: since)
        }
        if let since = choices.since[.modes] {
            items += records.markers.filter { $0.date >= since }.compactMap(controlChange)
            items += records.markers.filter { $0.date >= since }.compactMap(autoBolusRejected)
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

    /// The pump works nothing out for a bolus from a phone, so of its record only what it can say is taken: active insulin
    /// when the phone gave some, and the food's and the correction's units when it split them. For one faBolus sized, what
    /// its own calculator used stands in for all of that; the total stays the pump's.
    private func calculator(_ detail: BolusDetail?, pump: UInt32) -> NightscoutTreatment.Calculator? {
        guard let detail, var had = detail.calculation else { return nil }
        let total = had.totalUnits
        // Another pump may have given a bolus the same number.
        let used = detail.phoneCalculation.flatMap { $0.pump == pump ? $0 : nil }
        let isPhones =
            had.fromPhone == true
            || (used != nil && had.carbRatio == nil && had.correctionFactor == nil && had.targetMgdl == nil)
        if isPhones {
            if let used {
                had = used
            } else {
                if had.insulinOnBoard == 0 { had.insulinOnBoard = nil }
                if (had.foodUnits ?? 0) == 0, (had.correctionUnits ?? 0) == 0 {
                    had.foodUnits = nil
                    had.correctionUnits = nil
                }
                had.overridden = nil
                had.correctionDeclined = nil
            }
            had.fromPhone = true
        }
        return .init(
            bolus: detail.bolusId, glucose: had.glucose, carbs: detail.carbGrams.flatMap(Self.amount),
            insulinOnBoard: had.insulinOnBoard.flatMap(Self.signed), carbRatio: had.carbRatio.flatMap(Self.amount),
            correctionFactor: had.correctionFactor, target: had.targetMgdl,
            foodUnits: had.foodUnits.flatMap(Self.signed), correctionUnits: had.correctionUnits.flatMap(Self.signed),
            totalUnits: total.flatMap(Self.signed), overridden: had.overridden,
            correctionDeclined: had.correctionDeclined, fromPhone: had.fromPhone)
    }

    private func bolus(_ bolus: PumpBolus, _ sentWhole: (String) -> Bool) -> UploadItem? {
        guard let record = bolus.record, let units = Self.amount(bolus.units), units > 0 else { return nil }
        return treatment(record, .bolus, .bolus, at: bolus.date) {
            $0.insulin = units
            $0.programmed = bolus.requestedUnits.flatMap(Self.amount)
            $0.automatic = bolus.detail?.automatic
            if bolus.detail?.extended == true { $0.notes = "Extended" }
            // The two parts of an extended one share the reason, and only a part that went in short was stopped.
            if let requested = bolus.requestedUnits,
                case .stopped = BolusOutcome.settled(deliveredUnits: bolus.units, requestedUnits: requested)
            {
                $0.stopReason = bolus.detail?.stopReason?.rawValue
            }
            // Control-IQ's own has no calculator behind it. One sent with its details keeps them, whatever the switch
            // says now.
            let isWanted = choices.since[.calculator].map { bolus.date >= $0 } ?? false
            if bolus.detail?.automatic != true, isWanted || sentWhole(identity.name(record, .bolus)) {
                $0.calculator = calculator(bolus.detail, pump: record.pump)
            }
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
            case .tubingFilled: .tubingFill
            case .cannulaFilled: .siteChange
            case .sensorStarted: .sensorStart
            case .sensorJoined: .sensorJoin
            case .sensorStopped: .sensorStop
            }
        return treatment(change.record, .equipment, type, at: change.date) {
            $0.filledUnits = change.units.flatMap(Self.amount)
        }
    }

    /// The sensor in use, from the start the pump gives for it. The pump's log can't stand in: it says only that the pump
    /// joined a sensor started from Dexcom's app, and nothing of one started before the switch was turned on.
    func sensorChange(startedAt date: Date) -> UploadItem {
        let name = identity.name(sensorStarted: date)
        return UploadItem(
            name: name, kind: .sensorChange, date: date,
            body: .treatment(NightscoutTreatment(identifier: name, eventType: .sensorChange, createdAt: date)))
    }

    private func clockSet(_ marker: PumpMarker) -> UploadItem? {
        guard marker.kind == .clockSet, let moved = marker.movedBySeconds, moved != 0 else { return nil }
        return treatment(marker.record, .clock, .clockSet, at: marker.date) { $0.movedBySeconds = moved }
    }

    private func charging(_ marker: PumpMarker) -> UploadItem? {
        guard marker.kind == .chargingStarted || marker.kind == .chargingStopped else { return nil }
        let type: NightscoutTreatment.EventType =
            marker.kind == .chargingStarted ? .chargingStarted : .chargingStopped
        return treatment(marker.record, .charging, type, at: marker.date)
    }

    private func autoBolusRejected(_ marker: PumpMarker) -> UploadItem? {
        guard marker.kind == .autoBolusRejected else { return nil }
        return treatment(marker.record, .autoBolus, .autoBolusRejected, at: marker.date)
    }

    private func controlChange(_ marker: PumpMarker) -> UploadItem? {
        guard marker.kind == .controlChange, let control = marker.control else { return nil }
        return treatment(marker.record, .control, .controlChange, at: marker.date) {
            $0.controlIQChange = .init(state: control.rawValue, previous: marker.previousControl?.rawValue)
        }
    }

    /// Each time the pump raised an alarm, an alert or a reminder, named by that record, with when it was answered and when
    /// it cleared once those are known. Each counts only when the phone holds every record between: one still to come may
    /// have cleared it sooner. Once the site has it, it stays: a log that restarted or another pump's covers neither.
    private func notices(
        _ notices: [PumpNotice], coverage: Coverage?, since: Date, sentWhole: (String) -> Bool
    ) -> [UploadItem] {
        notices.enumerated().compactMap { i, raised -> UploadItem? in
            guard raised.raised, raised.date >= since else { return nil }
            let after = notices[(i + 1)...].filter {
                $0.kind == raised.kind && $0.number == raised.number && $0.record.pump == raised.record.pump
                    && $0.record.sequence > raised.record.sequence
            }
            func known(_ found: PumpNotice?) -> String? {
                guard let found else { return nil }
                if !sentWhole(identity.name(raised.record, .notice)) {
                    guard let coverage, coverage.pump == raised.record.pump,
                        coverage.ranges.contains(where: {
                            $0.contains(raised.record.sequence) && $0.contains(found.record.sequence)
                        })
                    else { return nil }
                }
                return NightscoutTime.text(found.date)
            }
            let (words, type): (String, NightscoutTreatment.EventType) =
                switch raised.kind {
                case .alarm: ("Alarm", .alarm)
                case .alert: ("Alert", .alert)
                case .malfunction: ("Malfunction", .alarm)
                case .cgmAlert: ("CGM alert", .alert)
                case .reminder: ("Reminder", .reminder)
                }
            // An answer is to the latest time it was raised; a clear ends them all.
            let answers = after.prefix { !$0.raised }
            return treatment(raised.record, .notice, type, at: raised.date) {
                $0.pumpNotice = .init(
                    kind: raised.kind.rawValue, number: raised.number, name: raised.name,
                    acknowledgedAt: known(answers.first { $0.step == .acknowledged }),
                    snoozedAt: known(answers.first { $0.step == .snoozed }),
                    clearedAt: known(after.first { $0.step == .cleared }))
                $0.notes = raised.name ?? "\(words) \(raised.number)"
            }
        }
    }

    private func check(_ marker: PumpMarker, _ boluses: [PumpBolus]) -> UploadItem? {
        guard let mgdl = marker.mgdl else { return nil }
        switch marker.kind {
        case .fingerstick, .calibration: break
        case .phoneGlucose: guard isTyped(marker, boluses) else { return nil }
        default: return nil
        }
        return treatment(marker.record, .check, .bgCheck, at: marker.date) {
            $0.glucose = mgdl
            if marker.kind == .calibration { $0.notes = "CGM calibration" }
        }
    }

    /// Whether the user typed the glucose a phone sent, by what faBolus kept of the first bolus of its own that was done
    /// after it. One from another app, or whose bolus gave nothing, isn't known to be typed. The pump's own numbers tell
    /// what came after: times from two syncs, or from either side of its clock being set, may not.
    private func isTyped(_ marker: PumpMarker, _ boluses: [PumpBolus]) -> Bool {
        let own = boluses.compactMap { bolus -> (after: UInt32, bolus: PumpBolus, used: BolusCalculation)? in
            guard let record = bolus.record, record.pump == marker.record.pump,
                record.sequence > marker.record.sequence, let used = bolus.detail?.phoneCalculation,
                used.pump == record.pump
            else { return nil }
            return (record.sequence - marker.record.sequence, bolus, used)
        }
        guard let next = own.min(by: { $0.after < $1.after }), next.bolus.date <= marker.date + Self.longestBolus else {
            return false
        }
        return next.used.glucoseTyped == true && next.used.glucose == marker.mgdl
    }

    /// Longer than a pump takes to finish any bolus: an extended one can run for 8 hours from when it starts.
    private static let longestBolus: TimeInterval = 10 * 60 * 60

    /// The longest a mode is drawn for with no record of its end.
    static let longestMode: TimeInterval = 24 * 60 * 60

    /// Each time in Exercise or Sleep, named by the record that began it. Like a stretch of basal, it is sent only when
    /// the phone holds every record between its ends, and one still running is given an end that moves on. Beside each goes
    /// what Control-IQ aims for meanwhile, which follower apps show; one of Exercise set to end by itself says when.
    private func modes(_ markers: [PumpMarker], coverage: Coverage, since: Date) -> [UploadItem] {
        let changes = markers.filter { marker in
            marker.record.pump == coverage.pump && [.sleep, .exercise, .normal].contains(marker.kind)
        }
        var began: [PumpMarker] = []
        // The pump may note the mode it is already in.
        for change in changes where change.kind != (began.last?.kind ?? .normal) { began.append(change) }
        return began.enumerated().flatMap { i, start -> [UploadItem] in
            guard start.kind != .normal, start.date >= since else { return [] }
            let next = i + 1 < began.count ? began[i + 1] : nil
            guard let to = next?.record.sequence ?? coverage.ranges.last?.upperBound, start.record.sequence <= to,
                coverage.ranges.contains(where: { $0.contains(start.record.sequence) && $0.contains(to) })
            else { return [] }
            let end = min(
                next?.date ?? Self.runningEnd(syncedAt: coverage.syncedAt),
                start.date.addingTimeInterval(Self.longestMode))
            let minutes = (end.timeIntervalSince(start.date) / 60 * 10_000).rounded() / 10_000
            guard minutes > 0 else { return [] }
            let isSleep = start.kind == .sleep
            let mode = treatment(start.record, .mode, isSleep ? .sleep : .exercise, at: start.date) {
                $0.duration = minutes
                if start.bySchedule != nil || start.plannedMinutes != nil {
                    $0.modeStart = .init(
                        startedBy: start.bySchedule.map { $0 ? "schedule" : "user" },
                        plannedMinutes: start.plannedMinutes)
                }
            }
            let target = treatment(start.record, .target, .temporaryTarget, at: start.date) {
                $0.duration = next == nil ? max(minutes, Double(start.plannedMinutes ?? 0)) : minutes
                $0.target = isSleep ? Self.sleepTarget : Self.exerciseTarget
                $0.reason = ControlIQActivityCopy.name(isSleep ? .sleep : .exercise)
            }
            return [mode, target]
        }
    }

    /// Control-IQ's own, mg/dL, the same for everyone.
    static let sleepTarget = 112.5...120.0, exerciseTarget = 140.0...160.0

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
        let sources = Self.sources(delivered)
        return zip(delivered.steps, sources).compactMap { step, source -> UploadItem? in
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
                if delivered.isStopped(step) { $0.reason = "Insulin stopped" }
                $0.stopReason = step.stopReason?.rawValue
                $0.rateSource = source?.rawValue
                $0.automatic = source?.isAutomatic
            }
        }
    }

    /// Who set each step's rate, and nobody while insulin is stopped. A Basal Rate Change record doesn't say: the Basal
    /// Delivery record after it does, within its five minutes, while the rate is the same. A record kept before this was
    /// doesn't either, and one read again only where something changed: while the rate stays the same, so does who set it.
    private static func sources(_ delivered: DeliveredBasal) -> [DeliveryChange.Source?] {
        let steps = delivered.steps
        func goesOn(_ a: DeliveredBasal.Step, _ b: DeliveredBasal.Step) -> Bool {
            a.end == b.start && abs(a.unitsPerHour - b.unitsPerHour) < 0.0005
                && !delivered.isStopped(a) && !delivered.isStopped(b)
        }
        var sources: [DeliveryChange.Source?] = []
        for (i, step) in steps.enumerated() {
            var source = step.source
            if source == nil, i + 1 < steps.count, goesOn(step, steps[i + 1]),
                step.end.timeIntervalSince(step.start) <= 330
            {
                source = steps[i + 1].source
            }
            if source == nil, i > 0, goesOn(steps[i - 1], step) { source = sources[i - 1] }
            sources.append(source)
        }
        return sources
    }

    /// The end a rate still running is sent with: a mark of the clock, so it changes only every `runningLead` / 2.
    public static func runningEnd(syncedAt: Date) -> Date {
        let step = runningLead / 2
        return Date(timeIntervalSince1970: ((syncedAt.timeIntervalSince1970 / step).rounded(.down) + 2) * step)
    }

    /// An amount to the pump's thousandths: its records hold single-precision numbers, so 2.35 reads 2.3499999046.
    /// `nil` for one that isn't a number, or is negative.
    static func amount(_ value: Double) -> Double? { value < 0 ? nil : signed(value) }

    /// The same for one that may be below 0.
    static func signed(_ value: Double) -> Double? { value.isFinite ? (value * 1000).rounded() / 1000 : nil }
}

extension DeliveredBasal {
    /// Pumping was suspended through `step`, as against a rate of 0 that Control-IQ chose.
    fileprivate func isStopped(_ step: Step) -> Bool {
        suspensions.contains { $0.lowerBound <= step.start && step.start < $0.upperBound }
    }
}
