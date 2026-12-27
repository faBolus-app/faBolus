import Foundation
import HistoryStore
import TandemMessages
import faBolusCore

/// What a batch of pump history records means to the app: chart glucose, boluses and carbs for the
/// history store, and the logbook's events. Every time is placed by the pump-clock anchor; a record
/// dated in the future beyond clock skew is dropped, never moved to now.
public struct PumpHistoryBatch: Sendable {
    public var glucose: [GlucoseReading] = []
    public var boluses: [BolusMarker] = []
    public var carbs: [CarbMarker] = []
    /// Basal rate changes, suspends and resumes, for the chart's basal line.
    public var deliveryChanges: [DeliveryChange] = []
    /// Cartridge, tubing and cannula fills and sensor sessions. Only when the pump's serial is known, as are the next
    /// two.
    public var equipmentChanges: [EquipmentChange] = []
    public var markers: [PumpMarker] = []
    public var notices: [PumpNotice] = []
    /// Newest first.
    public var events: [HistoryEvent] = []
    /// The sequence numbers the batch holds: every record but those dropped for a time in the future.
    public var sequences: Set<UInt32> = []
    /// The completed boluses among the records held, by bolus ID, so an unknown outcome can be settled from
    /// them later without searching the pump's log again.
    public var completedBoluses: [HistoryBolus] = []
    /// The newest record of a pump notification raised, cleared, acknowledged, dismissed or snoozed
    /// (`HistoryProjection.isNotificationRecord`): the session reads the alert lists again when it is newer
    /// than the lists it holds, because whether the pump raises a notice when one clears is unconfirmed.
    public var notificationChangedAt: Date?
    /// What the records say about each bolus beyond its amount, by bolus ID.
    public var bolusDetails: [BolusDetail] = []
    /// The latest profile edit the pump logged in these records, if any: the kept profile is read again.
    public var profileEditedAt: Date?
    /// Every record held, as the pump sent it, and the serial of its pump. None when the serial isn't known.
    public var log: [[UInt8]] = []
    public var pump: UInt32?

    public var isEmpty: Bool { log.isEmpty && saysNothing }

    /// None of the records means anything to the history store.
    var saysNothing: Bool {
        glucose.isEmpty && boluses.isEmpty && carbs.isEmpty && deliveryChanges.isEmpty
            && equipmentChanges.isEmpty && markers.isEmpty && notices.isEmpty && events.isEmpty
            && completedBoluses.isEmpty && bolusDetails.isEmpty && profileEditedAt == nil
    }
}

/// The history store, or anything else that keeps pump history. A failed write throws, so the session
/// doesn't credit records it couldn't keep and fetches them again on the next sync.
public protocol PumpHistorySink: Sendable {
    func record(_ batch: PumpHistoryBatch) async throws
    /// The logbook's events recorded so far, newest first, so a relaunch shows them without fetching the
    /// pump's history again (the session doesn't re-read what it already holds).
    func loadEvents(limit: Int) async -> [HistoryEvent]
    /// Forget the logbook's events and the chart's basal changes, when the pump they came from is forgotten
    /// or its log restarts.
    func clearEvents() async
    /// The completed boluses recorded so far (`PumpHistoryBatch.completedBoluses`), any order. Cleared with
    /// the logbook.
    func completedBoluses() async -> [HistoryBolus]
    /// The number of the record of `pump` written last, of those anything saved came from; `nil` when nothing did. Throws
    /// when that can't be told.
    func newestSequence(of pump: UInt32) async throws -> UInt32?
    /// Keeps records of a read back to a date (`PumpSession.readBack`), as the pump sent them and apart from the history.
    /// One that throws is read again.
    func keepReadBack(_ records: [[UInt8]], pump: UInt32) async throws
    /// Deletes what `keepReadBack` kept.
    func dropReadBack() async
}

extension PumpHistorySink {
    public func keepReadBack(_ records: [[UInt8]], pump: UInt32) async throws { throw CocoaError(.featureUnsupported) }
    public func dropReadBack() async {}
    public func newestSequence(of pump: UInt32) async throws -> UInt32? { throw CocoaError(.featureUnsupported) }
    public func loadEvents(limit: Int) async -> [HistoryEvent] { [] }
    public func clearEvents() async {}
    public func completedBoluses() async -> [HistoryBolus] { [] }
}

/// The completed bolus a history record shows, for settling a bolus: the same record HistoryStore keeps.
public typealias HistoryBolus = PumpBolusRecord

enum HistoryProjection {
    /// Decodes raw 26-byte records.
    static func events(_ records: [[UInt8]]) -> [any HistoryLogEvent] {
        records.map { HistoryLogParser.parse(record: $0) }
    }

    /// - Parameter pump: the serial of the pump the records are from, which each value kept is filed under.
    static func batch(
        _ records: [[UInt8]], anchor: PumpClockAnchor, now: Date, pump: UInt32? = nil
    ) -> PumpHistoryBatch {
        var batch = PumpHistoryBatch()
        batch.pump = pump
        func id(_ sequence: UInt32, _ pumpTime: UInt32) -> PumpRecordID? {
            pump.map { PumpRecordID(pump: $0, sequence: sequence, pumpTime: pumpTime) }
        }
        // The last basal rate kept, from either record, so the pump's Basal Delivery record every five
        // minutes adds a change only when the rate the line is at, or who set it, is another.
        var lastRate: (date: Date, unitsPerHour: Double, source: DeliveryChange.Source?)?
        func date(_ pumpTime: UInt32) -> Date? {
            let d = anchor.date(forPumpTime: pumpTime)
            return d <= now.addingTimeInterval(GlucoseFreshness.futureSkewTolerance) ? d : nil
        }
        for (e, raw) in zip(events(records), records) {
            // A record dropped for its date isn't kept, so it isn't counted as held either.
            guard let d = date(e.pumpTimeSec) else { continue }
            batch.sequences.insert(e.sequenceNum)
            if pump != nil { batch.log.append(raw) }
            let record = id(e.sequenceNum, e.pumpTimeSec)
            if let record {
                if let change = equipmentChange(e) {
                    batch.equipmentChanges.append(
                        EquipmentChange(date: d, kind: change.kind, units: change.units, record: record))
                }
                if let marker = marker(e) {
                    let mode = modeStart(e)
                    batch.markers.append(
                        PumpMarker(
                            date: d, kind: marker.kind, mgdl: marker.mgdl, bySchedule: mode?.bySchedule,
                            plannedMinutes: mode?.minutes, record: record))
                }
                if let moved = clockMove(e) {
                    batch.markers.append(PumpMarker(date: d, kind: .clockSet, movedBySeconds: moved, record: record))
                }
                if let change = controlChange(e) {
                    batch.markers.append(
                        PumpMarker(
                            date: d, kind: .controlChange, control: change.now, previousControl: change.before,
                            record: record))
                }
                if let notice = notice(e, date: d, record: record) { batch.notices.append(notice) }
            }
            if let reading = glucose(e) {
                batch.glucose.append(
                    GlucoseReading(
                        date: anchor.date(forPumpTime: reading.measuredAt), mgdl: reading.mgdl, record: record))
            }
            if let completed = completedBolus(e) { batch.completedBoluses.append(completed) }
            if isNotificationRecord(e) { batch.notificationChangedAt = max(batch.notificationChangedAt ?? d, d) }
            switch e {
            case let m as BolusCompletedHistoryLog where m.insulinDelivered > 0:
                batch.boluses.append(
                    BolusMarker(
                        date: d, units: Double(m.insulinDelivered), bolusId: m.bolusId,
                        requestedUnits: Double(m.insulinRequested), record: record))
            case let m as BolexCompletedHistoryLog where m.insulinDelivered > 0:
                batch.boluses.append(
                    BolusMarker(
                        date: d, units: Double(m.insulinDelivered), bolusId: m.bolusId,
                        requestedUnits: Double(m.insulinRequested), record: record))
            case let m as CarbEnteredHistoryLog where m.carbs > 0:
                batch.carbs.append(CarbMarker(date: d, grams: Double(m.carbs), record: record))
            case let m as BasalRateChangeHistoryLog:
                let rate = Double(m.commandBasalRate)
                if lastRate.map({ $0.date <= d }) ?? true { lastRate = (d, rate, nil) }
                batch.deliveryChanges.append(
                    DeliveryChange(date: d, kind: .basalRate, unitsPerHour: rate, record: record))
            case let m as BasalDeliveryHistoryLog:
                // With Control-IQ the rate changes every few minutes, and the pump writes few Basal Rate
                // Change records for it; the Basal Delivery record it writes every five minutes carries the
                // rate it commanded. Suspended (source 0) is left to the suspend and resume records.
                guard let rate = deliveryRate(m) else { break }
                let source = rateSource(m)
                if let last = lastRate, last.date <= d, last.source == source,
                    abs(last.unitsPerHour - rate) < 0.0005
                {
                    break
                }
                lastRate = (d, rate, source)
                batch.deliveryChanges.append(
                    DeliveryChange(date: d, kind: .basalRate, unitsPerHour: rate, source: source, record: record))
            case let m as PumpingSuspendedHistoryLog:
                batch.deliveryChanges.append(
                    DeliveryChange(date: d, kind: .suspended, stopReason: stopReason(m.reasonId), record: record))
            case is PumpingResumedHistoryLog:
                batch.deliveryChanges.append(DeliveryChange(date: d, kind: .resumed, record: record))
            default:
                break
            }
            if let detail = bolusDetail(e) { batch.bolusDetails.append(detail) }
            if isProfileEdit(e), batch.profileEditedAt.map({ $0 < d }) ?? true { batch.profileEditedAt = d }
            if let event = event(e, date: d) { batch.events.append(event) }
        }
        batch.events.sort { $0.date > $1.date }
        return batch
    }

    /// The reading a Dexcom G6 or G7 record holds, and the pump time it was measured. LOW and HIGH are the record's
    /// status, not its number, which is 0 for both on a G6 (tconnectsync's records from real pumps). A reading that
    /// arrives after a dropout is logged late, beside the time it was measured.
    static func glucose(_ e: any HistoryLogEvent) -> (mgdl: Int, measuredAt: UInt32)? {
        let status: Int, number: Int, measured: Int
        switch e {
        case let m as DexcomG6CGMHistoryLog:
            (status, number, measured) = (m.glucoseValueStatusRaw, m.currentGlucoseDisplayValue, m.timeStampSeconds)
        case let m as DexcomG7CGMHistoryLog:
            (status, number, measured) = (m.glucoseValueStatusRaw, m.currentGlucoseDisplayValue, m.egvTimestamp)
        default:
            return nil
        }
        let mgdl: Int
        switch status {
        case 0 where number > 0 && number < 1000: mgdl = number
        case 1: mgdl = GlucoseOutOfRange.high.historyMgdl
        case 2: mgdl = GlucoseOutOfRange.low.historyMgdl
        // 6 is "do not show, do not store".
        default: return nil
        }
        // A sensor holds a day of readings at most: any other time isn't this reading's.
        let logged = Int(e.pumpTimeSec)
        let isPlausible = measured <= logged && logged - measured <= 24 * 60 * 60
        return (mgdl, isPlausible ? UInt32(measured) : e.pumpTimeSec)
    }

    /// The fill, with its units, or the change to a sensor session a record shows. A session joined isn't a start: the
    /// pump may join the same sensor again.
    static func equipmentChange(_ e: any HistoryLogEvent) -> (kind: EquipmentChange.Kind, units: Double?)? {
        switch e {
        case let m as CartridgeFilledHistoryLog: return (.cartridgeFilled, Double(m.insulinActual))
        case let m as TubingFilledHistoryLog: return (.tubingFilled, Double(m.primeSize))
        case let m as CannulaFilledHistoryLog: return (.cannulaFilled, Double(m.primeSize))
        case is CgmStartSessionHistoryLog: return (.sensorStarted, nil)
        case is CgmJoinSessionHistoryLog, is CgmJoinSessionG7HistoryLog: return (.sensorJoined, nil)
        case is CgmStopSessionHistoryLog, is CgmStopSessionG7HistoryLog: return (.sensorStopped, nil)
        default: return nil
        }
    }

    /// How far a record says the pump's clock was moved, seconds: the time of day in milliseconds, or the date in days
    /// (Tandem's cloud schema, in tconnectsync). Setting both can write one record of each.
    static func clockMove(_ e: any HistoryLogEvent) -> Int? {
        switch e {
        case let m as TimeChangedHistoryLog: return (m.timeAfter - m.timePrior) / 1000
        case let m as DateChangeHistoryLog: return (m.dateAfter - m.datePrior) * 86_400
        default: return nil
        }
    }

    /// What Control-IQ may do with the insulin, now and before, when a record says that changed. Nil for a number
    /// Tandem doesn't name.
    static func controlChange(_ e: any HistoryLogEvent) -> (now: PumpMarker.Control, before: PumpMarker.Control?)? {
        func control(_ id: Int) -> PumpMarker.Control? {
            switch id {
            case 0: PumpMarker.Control.none
            case 1: .openLoop
            case 2: .pining
            case 3: .closedLoop
            default: nil
            }
        }
        guard let m = e as? ControlIQPcmChangeHistoryLog, let now = control(m.currentPcmId) else { return nil }
        return (now, control(m.previousPcmId))
    }

    /// How Sleep began, or how many minutes Exercise was set for. The pump notes what was asked for (1 to start Sleep,
    /// 0 for nothing) and whether Sleep was started on its screen (Tandem's cloud schema, in tconnectsync).
    static func modeStart(_ e: any HistoryLogEvent) -> (bySchedule: Bool?, minutes: Int?)? {
        guard let m = e as? ControlIQUserModeChangeHistoryLog else { return nil }
        switch ControlIQActivity(rawMode: m.currentUserMode) {
        case .normal: return nil
        case .sleep:
            if m.requestedActionRaw == 1 || m.sleepStartedByGuiRaw == 1 { return (false, nil) }
            return (m.requestedActionRaw == 0 ? true : nil, nil)
        case .exercise: return (nil, m.exerciseChoiceRaw == 1 && m.exerciseTime > 0 ? m.exerciseTime : nil)
        }
    }

    /// Why pumping was suspended or a bolus was cut short: one set of numbers for both (Tandem's cloud schema, in
    /// tconnectsync). Nil for any other, such as 3 for a bolus that ended as it should.
    static func stopReason(_ id: Int) -> StopReason? {
        switch id {
        case 0: .user
        case 1: .alarm
        case 2: .malfunction
        case 4: .phone
        case 6: .predictedLow
        default: nil
        }
    }

    /// What pumpX2 calls the reminders, by their numbers.
    static func reminderName(_ id: Int) -> String? {
        switch id {
        case 0: "Low glucose reminder"
        case 1: "High glucose reminder"
        case 2: "Site change reminder"
        case 3...6: "Meal bolus reminder"
        case 7: "After-bolus glucose reminder"
        case 8: "Additional bolus reminder"
        default: nil
        }
    }

    /// The alarm, alert, malfunction or reminder that a record says was raised, answered or cleared, under the name the
    /// logbook gives it.
    static func notice(_ e: any HistoryLogEvent, date: Date, record: PumpRecordID) -> PumpNotice? {
        func notice(_ kind: PumpNotice.Kind, _ number: Int, _ name: String?, _ step: PumpNotice.Step) -> PumpNotice {
            PumpNotice(date: date, kind: kind, number: number, name: name, step: step, record: record)
        }
        func alert(_ number: Int, _ step: PumpNotice.Step) -> PumpNotice {
            var name = AlertStatusResponse.name(for: number)?.title
            if name == nil {
                let copy = PumpAlertCopyOverlay.resolve(
                    kind: .alert, id: number, decodedTitle: "", decodedDetail: nil
                ).title
                name = copy.isEmpty ? nil : copy
            }
            return notice(.alert, number, name, step)
        }
        func alarm(_ number: Int, _ step: PumpNotice.Step) -> PumpNotice {
            notice(.alarm, number, AlarmStatusResponse.name(for: number)?.title, step)
        }
        func cgm(_ number: Int, _ step: PumpNotice.Step) -> PumpNotice {
            let name = CGMAlertStatusResponse.name(for: number).map {
                PumpAlertCopyOverlay.resolve(
                    kind: .cgmAlert, id: number, decodedTitle: $0.title, decodedDetail: $0.detail
                ).title
            }
            return notice(.cgmAlert, number, name, step)
        }
        func reminder(_ number: Int, _ step: PumpNotice.Step) -> PumpNotice {
            notice(.reminder, number, reminderName(number), step)
        }
        switch e {
        case let m as AlarmActivatedHistoryLog: return alarm(m.alarmId, .raised)
        case let m as AlarmAckHistoryLog: return alarm(m.alarmId, .acknowledged)
        case let m as AlarmClearedHistoryLog: return alarm(m.alarmId, .cleared)
        case let m as AlertActivatedHistoryLog: return alert(m.alertId, .raised)
        case let m as AlertAckHistoryLog: return alert(m.alertId, .acknowledged)
        case let m as AlertClearedHistoryLog: return alert(m.alertId, .cleared)
        case let m as MalfunctionHistoryLog: return notice(.malfunction, m.malfId, nil, .raised)
        case let m as CgmAlertActivatedHistoryLog: return cgm(m.alertId, .raised)
        case let m as CgmAlertActivatedDexHistoryLog: return cgm(m.alertId, .raised)
        case let m as CgmAlertActivatedFsl2HistoryLog: return cgm(m.alertId, .raised)
        case let m as CgmAlertAckHistoryLog: return cgm(m.alertId, .acknowledged)
        case let m as CgmAlertAckDexHistoryLog: return cgm(m.alertId, .acknowledged)
        case let m as CgmAlertClearedHistoryLog: return cgm(m.alertId, .cleared)
        case let m as CgmAlertClearedDexHistoryLog: return cgm(m.alertId, .cleared)
        case let m as CgmAlertClearedFsl2HistoryLog: return cgm(m.alertId, .cleared)
        case let m as ReminderActivatedHistoryLog: return reminder(m.reminderId, .raised)
        case let m as ReminderDismissedHistoryLog: return reminder(m.reminderId, .acknowledged)
        case let m as ReminderSnoozedHistoryLog: return reminder(m.reminderId, .snoozed)
        default: return nil
        }
    }

    /// The fingerstick, calibration, Control-IQ mode or refused bolus, or charging, a record shows.
    ///
    /// The BG record names its source, 0 typed in and 1 taken from the CGM by the calculator (Tandem's cloud schema, in
    /// tconnectsync). With a bolus from a phone it says 0 whichever it was, and where it was entered says 1, remotely.
    /// One used to calibrate comes with a calibration record of the same BG in the same second (pumpX2's
    /// captures: 3 of 3, and none of 199 others), which then stands for both.
    static func marker(_ e: any HistoryLogEvent) -> (kind: PumpMarker.Kind, mgdl: Int?)? {
        func check(_ kind: PumpMarker.Kind, _ mgdl: Int) -> (kind: PumpMarker.Kind, mgdl: Int?)? {
            CalculatorGlucose.isValid(mgdl: mgdl) ? (kind, mgdl) : nil
        }
        switch e {
        case let m as BGHistoryLog where m.bgSourceId == 0 && m.cgmCalibration == 0:
            return check(m.bgSourceType == 0 ? .fingerstick : .phoneGlucose, m.bg)
        case let m as CgmCalibrationHistoryLog: return check(.calibration, m.value)
        case let m as CgmCalibrationGxHistoryLog: return check(.calibration, m.value)
        case let m as CgmCalibrationG7HistoryLog: return check(.calibration, m.bg)
        case let m as ControlIQUserModeChangeHistoryLog:
            switch ControlIQActivity(rawMode: m.currentUserMode) {
            case .normal: return (.normal, nil)
            case .sleep: return (.sleep, nil)
            case .exercise: return (.exercise, nil)
            }
        case is AaAutoBolusRejectedHistoryLog: return (.autoBolusRejected, nil)
        case is ChargingStartedHistoryLog: return (.chargingStarted, nil)
        case is ChargingStoppedHistoryLog: return (.chargingStopped, nil)
        default: return nil
        }
    }

    /// The rate a Basal Delivery record says the pump commanded, U/h: `commandedRate` in milliunits an hour
    /// (pumpX2's records: a temp rate's 1600 beside a profile's 1000). Nil while suspended, for a source
    /// pumpX2 doesn't name, and for the 0xFFFF a rate field holds when it doesn't apply.
    static func deliveryRate(_ m: BasalDeliveryHistoryLog) -> Double? {
        guard (1...4).contains(m.commandedRateSource), m.commandedRate != 0xFFFF else { return nil }
        return Double(m.commandedRate) / 1000
    }

    /// Who set a Basal Delivery record's rate. Nil for suspended (0), and for a number pumpX2 doesn't name.
    static func rateSource(_ m: BasalDeliveryHistoryLog) -> DeliveryChange.Source? {
        switch m.commandedRateSource {
        case 1: .profile
        case 2: .tempRate
        case 3: .controlIQ
        case 4: .tempRateWithControlIQ
        default: nil
        }
    }

    /// A record of a pump notification raised, cleared, acknowledged, dismissed or snoozed, of any kind: an
    /// alert, alarm, reminder, CGM alert or malfunction (pumpX2's history log types).
    static func isNotificationRecord(_ event: any HistoryLogEvent) -> Bool {
        switch event {
        case is AlertActivatedHistoryLog, is AlertClearedHistoryLog, is AlertAckHistoryLog,
            is AlarmActivatedHistoryLog, is AlarmClearedHistoryLog, is AlarmAckHistoryLog,
            is ReminderActivatedHistoryLog, is ReminderDismissedHistoryLog, is ReminderSnoozedHistoryLog,
            is CgmAlertActivatedHistoryLog, is CgmAlertActivatedDexHistoryLog, is CgmAlertActivatedFsl2HistoryLog,
            is CgmAlertClearedHistoryLog, is CgmAlertClearedDexHistoryLog, is CgmAlertClearedFsl2HistoryLog,
            is CgmAlertAckHistoryLog, is CgmAlertAckDexHistoryLog, is MalfunctionHistoryLog,
            is MalfunctionAckHistoryLog, is DismissNotificationResponseHistoryLog:
            return true
        default:
            return false
        }
    }

    /// What a record says about its bolus beyond the amount. Control-IQ's own boluses are BolusDelivery's
    /// source 7 (pumpX2's CONTROL_IQ_AUTO_BOLUS, the logbook's auto-correction); a later part (requestedLater,
    /// type bit 2) or an extended-bolus record marks it extended; the calculator request's carb amount is the
    /// carbs entered with it (pumpX2's BolusRequestedMsg1, grams). The three request records hold what the calculator
    /// had, its carb ratio in thousandths (Tandem's cloud schema, in tconnectsync). Type 3 is a bolus
    /// from a phone, and so are options 4, 5 and 8 (that schema's "BLE" boluses).
    static func bolusDetail(_ e: any HistoryLogEvent) -> BolusDetail? {
        switch e {
        case let m as BolusDeliveryHistoryLog:
            return BolusDetail(
                bolusId: m.bolusID, automatic: m.bolusSource == 7,
                extended: m.requestedLater > 0 || m.bolusTypeBitmask & 2 != 0)
        case let m as BolusRequestedMsg1HistoryLog:
            return BolusDetail(
                bolusId: m.bolusId, carbGrams: Double(max(0, m.carbAmount)),
                calculation: BolusCalculation(
                    glucose: m.bg > 0 ? m.bg : nil, insulinOnBoard: Double(m.iob),
                    carbRatio: m.carbRatio > 0 ? Double(m.carbRatio) / 1000 : nil, fromPhone: m.bolusTypeId == 3))
        case let m as BolusRequestedMsg2HistoryLog:
            return BolusDetail(
                bolusId: m.bolusId,
                calculation: BolusCalculation(
                    correctionFactor: m.isf > 0 ? m.isf : nil, targetMgdl: m.targetBG > 0 ? m.targetBG : nil,
                    overridden: m.userOverride, correctionDeclined: m.declinedCorrection,
                    fromPhone: [4, 5, 8].contains(m.options) ? true : nil))
        case let m as BolusRequestedMsg3HistoryLog:
            return BolusDetail(
                bolusId: m.bolusId,
                calculation: BolusCalculation(
                    foodUnits: Double(m.foodBolusSize), correctionUnits: Double(m.correctionBolusSize),
                    totalUnits: Double(m.totalBolusSize)))
        case let m as BolexActivatedHistoryLog:
            return BolusDetail(bolusId: m.bolusId, extended: true)
        case let m as BolexCompletedHistoryLog:
            return BolusDetail(bolusId: m.bolusId, extended: true, stopReason: stopReason(m.completionStatusId))
        case let m as BolusCompletedHistoryLog:
            return stopReason(m.completionStatusId).map { BolusDetail(bolusId: m.bolusId, stopReason: $0) }
        default:
            return nil
        }
    }

    /// A record of an edit to a delivery profile: a segment, the profile itself, its bolus settings or the
    /// profile list. Only that something changed is used; the segment record's values look misdecoded.
    static func isProfileEdit(_ e: any HistoryLogEvent) -> Bool {
        e is IdpTimeDependentSegmentHistoryLog || e is IdpActionHistoryLog || e is IdpActionMsg2HistoryLog
            || e is IdpBolusHistoryLog || e is IdpListHistoryLog
    }

    /// Completed boluses among `records`.
    static func completedBoluses(_ records: [[UInt8]]) -> [HistoryBolus] {
        events(records).compactMap(completedBolus)
    }

    /// The completed bolus a record shows, if it shows one.
    static func completedBolus(_ event: any HistoryLogEvent) -> HistoryBolus? {
        switch event {
        case let m as BolusCompletedHistoryLog:
            return HistoryBolus(
                sequence: m.sequenceNum, bolusId: m.bolusId, pumpTime: m.pumpTimeSec,
                deliveredUnits: Double(m.insulinDelivered), requestedUnits: Double(m.insulinRequested))
        case let m as BolexCompletedHistoryLog:
            return HistoryBolus(
                sequence: m.sequenceNum, bolusId: m.bolusId, pumpTime: m.pumpTimeSec,
                deliveredUnits: Double(m.insulinDelivered), requestedUnits: Double(m.insulinRequested))
        default:
            return nil
        }
    }

    /// The bolus ID a record names when the record shows the pump started the bolus: the initiate records
    /// newer firmware writes, and requested, activated, delivering and completed. Such a record means the
    /// bolus isn't absent from history, even before it completes.
    ///
    /// The permission records (types 338 and 297) are left out on purpose: the pump writes one when it
    /// grants permission (the capture of bolus 3 has one naming it), and a granted permission that no
    /// InitiateBolus followed is exactly the bolus that never started.
    static func bolusId(of e: any HistoryLogEvent) -> Int? {
        switch e {
        case let m as BolusCompletedHistoryLog: return m.bolusId
        case let m as BolusDeliveryHistoryLog: return m.bolusID
        case let m as BolusActivatedHistoryLog: return m.bolusId
        case let m as BolusRequestedMsg1HistoryLog: return m.bolusId
        case let m as BolusRequestedMsg2HistoryLog: return m.bolusId
        case let m as BolusRequestedMsg3HistoryLog: return m.bolusId
        case let m as BolexActivatedHistoryLog: return m.bolusId
        case let m as BolexCompletedHistoryLog: return m.bolusId
        case let m as InitiateBolusRequestMsg1HistoryLog: return m.bolusId
        case let m as InitiateBolusRequestMsg2HistoryLog: return m.bolusId
        case let m as InitiateBolusRequestMsg3HistoryLog: return m.bolusId
        case let m as InitiateBolusResponseHistoryLog: return m.bolusId
        default: return nil
        }
    }

    /// The pump's clock was changed: records on either side of it aren't on one timeline.
    static func isClockChange(_ e: any HistoryLogEvent) -> Bool {
        e is TimeChangedHistoryLog || e is DateChangeHistoryLog
    }

    /// The completion statuses counted as a bolus cut short, by their assumed meanings (guess #19):
    /// stopped on the pump (0), by an alarm (1) or a malfunction (2), from the phone (4), or for a predicted
    /// low (6). Delivered (3), a request the pump refused (5) and a value it doesn't know count as delivered.
    static let abortedCompletionStatuses: Set<Int> = [0, 1, 2, 4, 6]

    /// A stopped bolus's entry, named by why it stopped, from what the completion status is taken to mean
    /// (guess #19). A t:slim at API 4.0 records 0 for a cancel from the phone and from its own screen
    /// alike, so 0 doesn't say which.
    static func stoppedTitle(_ status: BolusCompletedHistoryLog.CompletionStatus?) -> String {
        switch status {
        case .userAborted: return "Bolus cancelled"
        case .terminatedByAlarm: return "Bolus stopped by an alarm"
        case .terminatedByMalfunction: return "Bolus stopped by a malfunction"
        case .abortedViaWirelessLink: return "Bolus cancelled from a phone"
        case .abortedForPredictedLow: return "Bolus stopped for a predicted low"
        case .completed, .rejectedViaWirelessLink, nil: return "Bolus stopped"
        }
    }

    /// The logbook's entry for a record, or `nil` for records it doesn't show (CGM samples, which the
    /// chart shows, and types with nothing to say).
    static func event(_ e: any HistoryLogEvent, date: Date) -> HistoryEvent? {
        func u(_ f: Float) -> String { String(format: "%.2f U", f) }
        let seq = e.sequenceNum
        func named(_ name: (title: String, detail: String?)?, _ fallback: String, _ id: Int) -> (String, String) {
            name.map { ($0.title, $0.detail ?? "") } ?? (fallback, "id \(id)")
        }
        // An alert TandemKit doesn't name gets the same copy the live alert shows (`PumpReadings.alert`).
        func alertNamed(_ id: Int) -> (String, String) {
            if let name = AlertStatusResponse.name(for: id) { return (name.title, name.detail ?? "") }
            let copy = PumpAlertCopyOverlay.resolve(kind: .alert, id: id, decodedTitle: "Alert", decodedDetail: nil)
            return copy.detail.isEmpty ? ("Alert", "id \(id)") : copy
        }
        // The same for a CGM alert, whose words the live one may have changed.
        func cgmAlertNamed(_ id: Int) -> (String, String) {
            guard let name = CGMAlertStatusResponse.name(for: id) else { return ("CGM alert", "id \(id)") }
            return PumpAlertCopyOverlay.resolve(
                kind: .cgmAlert, id: id, decodedTitle: name.title, decodedDetail: name.detail)
        }
        // A bolus that went in short is "stopped", with what it asked for: a standard bolus when its status
        // says it was cut short, an extended one whenever it went in short. Short by the outcome's own rule,
        // so the logbook and the bolus's outcome agree.
        func short(_ delivered: Float, of requested: Float) -> Bool {
            if case .stopped = BolusOutcome.settled(
                deliveredUnits: Double(delivered), requestedUnits: Double(requested))
            {
                return true
            }
            return false
        }
        func stopped(_ delivered: Float, of requested: Float) -> String {
            "\(formatUnits(Double(delivered))) of \(formatUnits(Double(requested)))"
        }
        // A calibration's BG, as the BG entry's record shows one; a value outside what a BG can be says nothing.
        func calibrated(_ mgdl: Int) -> HistoryEvent {
            HistoryEvent(
                id: seq, date: date, category: .cgmCalibration, title: "CGM calibrated",
                detail: CalculatorGlucose.isValid(mgdl: mgdl) ? "BG \(mgdl) mg/dL" : "")
        }
        switch e {
        case let m as BolusCompletedHistoryLog
        where Self.abortedCompletionStatuses.contains(m.completionStatusId)
            && short(m.insulinDelivered, of: m.insulinRequested):
            return HistoryEvent(
                id: seq, date: date, category: .bolus, title: Self.stoppedTitle(m.completionStatus),
                detail: stopped(m.insulinDelivered, of: m.insulinRequested))
        case let m as BolusCompletedHistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .bolus, title: "Bolus delivered", detail: u(m.insulinDelivered))
        case let m as BolusDeliveryHistoryLog where m.bolusSource == 7:
            return HistoryEvent(id: seq, date: date, category: .autoCorrection, title: "Control-IQ auto-corrected")
        case let m as BolexCompletedHistoryLog where short(m.insulinDelivered, of: m.insulinRequested):
            return HistoryEvent(
                id: seq, date: date, category: .bolus, title: "Extended bolus stopped",
                detail: stopped(m.insulinDelivered, of: m.insulinRequested))
        case let m as BolexCompletedHistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .bolus, title: "Extended bolus", detail: u(m.insulinDelivered))
        case let m as CarbEnteredHistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .carbs, title: "Carbs entered", detail: String(format: "%.0f g", m.carbs)
            )
        case let m as BGHistoryLog:
            return HistoryEvent(id: seq, date: date, category: .bg, title: "BG entered", detail: "\(m.bg) mg/dL")
        case let m as BasalRateChangeHistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .basal, title: "Basal rate change", detail: u(m.commandBasalRate) + "/hr"
            )
        case let m as TempRateActivatedHistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .tempRate, title: "Temp rate started",
                detail: String(format: "%.0f%%", m.percent))
        case is TempRateCompletedHistoryLog:
            return HistoryEvent(id: seq, date: date, category: .tempRate, title: "Temp rate ended")
        case is AaAutoBolusRejectedHistoryLog:
            // pumpx2's "AA Auto Bolus Rejected": the record carries no reason, so none is given.
            return HistoryEvent(
                id: seq, date: date, category: .couldNotDeliver, title: "Control-IQ auto-bolus rejected")
        case let m as CorrectionDeclinedHistoryLog:
            // The bolus calculator's correction, declined for a bolus: not Control-IQ.
            return HistoryEvent(
                id: seq, date: date, category: .bolus, title: "Correction declined",
                detail: m.bg > 0 ? "BG \(m.bg) mg/dL" : "")
        case let m as PumpingSuspendedHistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .pumping, title: "Insulin suspended",
                detail: m.reasonId == 0 ? "" : "reason \(m.reasonId)")
        case is PumpingResumedHistoryLog:
            return HistoryEvent(id: seq, date: date, category: .pumping, title: "Insulin resumed")
        case let m as CartridgeFilledHistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .cartridge, title: "Cartridge filled", detail: u(m.insulinActual))
        case is CannulaFilledHistoryLog:
            return HistoryEvent(id: seq, date: date, category: .cartridge, title: "Cannula filled")
        case is TubingFilledHistoryLog:
            return HistoryEvent(id: seq, date: date, category: .cartridge, title: "Tubing filled")
        case is CartridgeInsertedHistoryLog:
            return HistoryEvent(id: seq, date: date, category: .cartridge, title: "Cartridge inserted")
        case is CartridgeRemovedHistoryLog:
            return HistoryEvent(id: seq, date: date, category: .cartridge, title: "Cartridge removed")
        case let m as AlarmActivatedHistoryLog:
            let n = named(AlarmStatusResponse.name(for: m.alarmId), "Alarm", m.alarmId)
            return HistoryEvent(id: seq, date: date, category: .alarm, title: n.0, detail: n.1)
        case let m as AlarmClearedHistoryLog:
            let n = named(AlarmStatusResponse.name(for: m.alarmId), "Alarm", m.alarmId)
            return HistoryEvent(id: seq, date: date, category: .alarm, title: n.0 + " cleared")
        case let m as AlarmAckHistoryLog:
            let n = named(AlarmStatusResponse.name(for: m.alarmId), "Alarm", m.alarmId)
            return HistoryEvent(id: seq, date: date, category: .alarm, title: n.0 + " acknowledged")
        case let m as AlertActivatedHistoryLog:
            let n = alertNamed(m.alertId)
            return HistoryEvent(id: seq, date: date, category: .alert, title: n.0, detail: n.1)
        case let m as AlertClearedHistoryLog:
            let n = alertNamed(m.alertId)
            return HistoryEvent(id: seq, date: date, category: .alert, title: n.0 + " cleared")
        case let m as AlertAckHistoryLog:
            let n = alertNamed(m.alertId)
            return HistoryEvent(id: seq, date: date, category: .alert, title: n.0 + " acknowledged")
        case let m as CgmAlertActivatedHistoryLog:
            let n = cgmAlertNamed(m.alertId)
            return HistoryEvent(id: seq, date: date, category: .cgmAlert, title: n.0, detail: n.1)
        case let m as CgmAlertActivatedDexHistoryLog:
            let n = cgmAlertNamed(m.alertId)
            return HistoryEvent(id: seq, date: date, category: .cgmAlert, title: n.0, detail: n.1)
        // The Dexcom session and calibration records pumpX2 names, for the CGM history.
        case is CgmStartSessionHistoryLog:
            return HistoryEvent(id: seq, date: date, category: .cgmSession, title: "Sensor session started")
        case is CgmJoinSessionHistoryLog, is CgmJoinSessionG7HistoryLog:
            return HistoryEvent(id: seq, date: date, category: .cgmSession, title: "Sensor session joined")
        case is CgmStopSessionHistoryLog, is CgmStopSessionG7HistoryLog:
            return HistoryEvent(id: seq, date: date, category: .cgmSession, title: "Sensor session stopped")
        case let m as CgmCalibrationHistoryLog:
            return calibrated(m.value)
        case let m as CgmCalibrationGxHistoryLog:
            return calibrated(m.value)
        case let m as CgmCalibrationG7HistoryLog:
            return calibrated(m.bg)
        case let m as CgmBleCalibrationEvtG7HistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .cgmCalibration,
                title: m.isCalibrationAccepted ? "Sensor took the calibration" : "Sensor didn't take the calibration")
        case let m as ReminderActivatedHistoryLog:
            return HistoryEvent(
                id: seq, date: date, category: .reminder, title: "Reminder", detail: "id \(m.reminderId)")
        default:
            return nil
        }
    }
}
