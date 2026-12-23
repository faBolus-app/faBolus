import Foundation
import TandemMessages
import faBolusCore

/// Ties the pump's wall clock to the phone's. The pump stamps glucose, boluses and history in its own
/// local seconds since 2008 (TimeSinceReset's `currentTime`), and its clock is set by hand: it may be in
/// another time zone, or an hour off after a DST change nobody made on the pump. So a pump time is placed
/// by the measured offset between the two clocks, never by reading it as the phone's local time.
public struct PumpClockAnchor: Sendable, Equatable {
    /// The pump's clock when it answered.
    public let pumpTime: UInt32
    /// When the answer arrived, by the phone's clock.
    public let phoneTime: Date

    public init(pumpTime: UInt32, phoneTime: Date) {
        self.pumpTime = pumpTime
        self.phoneTime = phoneTime
    }

    /// The phone time a pump timestamp names.
    public func date(forPumpTime t: UInt32) -> Date {
        phoneTime.addingTimeInterval(TimeInterval(Int64(t) - Int64(pumpTime)))
    }

    /// The pump's clock at a phone time.
    public func pumpTime(at date: Date) -> UInt32 {
        let t = Double(pumpTime) + date.timeIntervalSince(phoneTime)
        return UInt32(clamping: Int64(t.rounded(.down)))
    }
}

/// What the basal state is decided from, each part kept from its own read: the rate CurrentBasalStatus
/// reports, the home screen's basal icon, and the percent TempRate reports. Deciding from all of them lets
/// the reads answer in any order, as t:connect's dashboard does: a rate read while the pump is suspended
/// doesn't end the suspension, and the rate is there again when the icon says delivery is back.
struct PumpBasalParts: Sendable, Equatable {
    var rate: Observed<Double>?
    /// CurrentBasalStatus's modified bits, on a pump whose read plan takes the basal state from them: read
    /// with the rate, in the same reply. They decide the state before the mirror's icon does.
    var flags: Observed<Int>?
    /// `nil` inside for an icon id TandemKit doesn't name.
    var icon: Observed<HomeScreenMirrorResponse.BasalStatusIcon?>?
    /// The running temp rate's percent, `nil` inside when TempRate says none is running. Dropped when the
    /// icon stops showing a temp rate, so the next one's percent is read again.
    var tempPercent: Observed<Int?>?

    /// The state, dated by the oldest read it rests on. A suspension, Basal-IQ's and a zero temp rate rest
    /// on the icon alone: no basal is delivered, whatever rate was last read.
    var state: Observed<BasalDeliveryState>? {
        let byIcon: BasalDeliveryState? =
            switch icon?.value {
            case .suspend: .suspended
            case .basalIQSuspend: .basalIQSuspended
            // t:connect reads no percent for a zero temp rate: it is 0 % by its name.
            case .zeroTempRate: .tempRate(unitsPerHour: 0, percent: 0)
            default: nil
            }
        if let rate, let flags {
            // Tandem's Mobi app's reading, on a pump whose plan takes the state from the basal status's flags:
            // the suspended bit first, then the icon (a suspension, Basal-IQ's, or a zero temp rate), then a temp
            // rate. The algorithm's bit changes only the rate, which the rate already shows.
            let bits = PumpBasalFlags(flags.value)
            if bits.suspended {
                return Observed(.suspended, measuredAt: rate.measuredAt, receivedAt: rate.receivedAt)
            }
            if let icon, let byIcon {
                // It rests on the flags too, so it is as old as the older of the two.
                let older = icon.measuredAt < rate.measuredAt
                return Observed(
                    byIcon, measuredAt: older ? icon.measuredAt : rate.measuredAt,
                    receivedAt: older ? icon.receivedAt : rate.receivedAt)
            }
            let value: BasalDeliveryState =
                bits.tempRate
                ? .tempRate(unitsPerHour: rate.value, percent: tempPercent?.value ?? nil)
                : .active(unitsPerHour: rate.value)
            return Observed(value, measuredAt: rate.measuredAt, receivedAt: rate.receivedAt)
        }
        if let icon, let byIcon { return Observed(byIcon, measuredAt: icon.measuredAt, receivedAt: icon.receivedAt) }
        guard let rate else { return nil }
        let value: BasalDeliveryState =
            icon?.value == .tempRate
            ? .tempRate(unitsPerHour: rate.value, percent: tempPercent?.value ?? nil)
            : .active(unitsPerHour: rate.value)
        var dated = Observed(value, measuredAt: rate.measuredAt, receivedAt: rate.receivedAt)
        if let icon, icon.measuredAt < rate.measuredAt {
            dated.measuredAt = icon.measuredAt
            dated.receivedAt = icon.receivedAt
        }
        return dated
    }

    /// The icon shows a temp rate whose percent hasn't been read.
    var needsTempPercent: Bool { icon?.value == .tempRate && tempPercent == nil }

    /// Moves the parts' times with the phone's clock, as `PumpState.phoneClockSet(by:)` moves the state's.
    mutating func phoneClockSet(by seconds: TimeInterval) {
        func move<T>(_ reading: inout Observed<T>?) {
            reading?.measuredAt.addTimeInterval(seconds)
            reading?.receivedAt.addTimeInterval(seconds)
        }
        move(&rate)
        move(&flags)
        move(&icon)
        move(&tempPercent)
    }
}

/// The pump's open notifications, kept by kind: each status read replaces only its own kind.
struct PumpAlertLists: Sendable, Equatable {
    var byKind: [PumpAlertKind: [PumpAlert]] = [:]
    var malfunctions: [PumpAlert] = []
    /// What's known about clearing on this pump, from which each alert's `remoteClear` is decided.
    var classClears: RemoteClearEvidence?
    var unitClears: RemoteClearEvidence?
    /// When the G7 grace period ends, from the CGM status read when CGM alert 32 was raised, and the time of
    /// the latest alert reply, from which the time left is counted.
    var graceEndsAt: Date?
    var asOf: Date?
    /// The read plan in force at the last reply: whether malfunction twins are left out, and whether
    /// malfunctions get Tandem's table and code.
    var plan: PumpReadPlan = .tconnect
    /// The highest alarm, alert or malfunction the pump reported (HighestAAM), for a malfunction's code.
    var highestAam: (id: Int, fault: Int)?
    /// Ids of notifications that went from their list since the malfunctions were last read. Their twins may
    /// still be in the malfunction list read before, so they stay out until the malfunctions are read again
    /// (which the session asks for at once, `needsMalfunctionRead`).
    var clearedSinceMalfunctionRead: Set<Int> = []

    /// A notification went on a pump that reports twins: the malfunctions read before may hold its twin.
    var needsMalfunctionRead: Bool { plan.filtersMalfunctionTwins && !clearedSinceMalfunctionRead.isEmpty }
    /// New malfunction bits no notification read so far explains, on a pump that reports twins: each may be the
    /// twin of a notification whose list hasn't been read since (a notice lost, or the malfunction read already
    /// on the wire when it was raised). Held back until every list has been read after the malfunction reply
    /// (`listsToReadForPending`), or until the session gives up waiting and lets them stand.
    var pendingMalfunctions: Set<Int> = []
    /// The lists still to be read before the pending malfunctions may stand.
    var listsToReadForPending: Set<PumpAlertKind> = []

    static func == (a: Self, b: Self) -> Bool {
        a.byKind == b.byKind && a.malfunctions == b.malfunctions && a.classClears == b.classClears
            && a.unitClears == b.unitClears && a.graceEndsAt == b.graceEndsAt && a.asOf == b.asOf
            && a.plan == b.plan && a.highestAam?.id == b.highestAam?.id && a.highestAam?.fault == b.highestAam?.fault
            && a.clearedSinceMalfunctionRead == b.clearedSinceMalfunctionRead
            && a.pendingMalfunctions == b.pendingMalfunctions && a.listsToReadForPending == b.listsToReadForPending
    }

    /// Lets the pending malfunctions stand: every list was read after them, or the wait for one ended.
    mutating func releasePendingMalfunctions() {
        pendingMalfunctions = []
        listsToReadForPending = []
    }

    /// Moves the grace period's times with the phone's clock, as `PumpState.phoneClockSet(by:)` moves the
    /// state's: both are phone-clock times, so the next alert reply, stamped on the clock as set, counts the
    /// time left from the same clock.
    mutating func phoneClockSet(by seconds: TimeInterval) {
        graceEndsAt?.addTimeInterval(seconds)
        asOf?.addTimeInterval(seconds)
    }

    /// The grace period's time left at the latest alert reply, seconds.
    var graceSecondsLeft: Int? {
        guard let graceEndsAt, let asOf else { return nil }
        return Int(graceEndsAt.timeIntervalSince(asOf).rounded(.down))
    }

    /// CGM alert 32, the grace period ending soon.
    static let graceEndingAlertId = 32

    /// The malfunctions that are the pump's own: on a pump that reports a twin beside each notification, a
    /// malfunction whose bit is the id of an alarm, alert, reminder or CGM alert showing is that twin, and is
    /// left out, as jwoglom's driver leaves it out.
    var realMalfunctions: [PumpAlert] {
        guard plan.filtersMalfunctionTwins else { return malfunctions }
        let notificationIds = Set(PumpAlertKind.allCases.flatMap { byKind[$0] ?? [] }.map(\.id))
            .union(clearedSinceMalfunctionRead).union(pendingMalfunctions)
        return malfunctions.filter { !notificationIds.contains($0.id) }.map(describedMalfunction)
    }

    /// Tandem's table and code for a malfunction, on a pump whose plan reads its code; otherwise as decoded. The
    /// code goes in `faultCode`, which the app shows, never in the text a notification posts: the code arrives
    /// after the malfunction, and a notification whose text changed would be posted again.
    private func describedMalfunction(_ alert: PumpAlert) -> PumpAlert {
        guard plan.readsMalfunctionCode else { return alert }
        let code = highestAam.flatMap { $0.id == alert.id ? PumpMalfunctionCopy.code(id: $0.id, fault: $0.fault) : nil }
        return PumpAlert(
            id: alert.id, kind: alert.kind, title: PumpMalfunctionCopy.title,
            detail: PumpMalfunctionCopy.detail(bit: alert.id), isDismissable: false,
            malfunctionCode: alert.malfunctionCode, escalation: alert.escalation, faultCode: code)
    }

    /// The malfunctions standing, on a pump whose plan reads their code: the set the code is asked for.
    var malfunctionsNeedingCode: Set<Int> {
        plan.readsMalfunctionCode ? Set(realMalfunctions.map(\.id)) : []
    }

    var merged: [PumpAlert] {
        (PumpAlertKind.allCases.flatMap { byKind[$0] ?? [] } + realMalfunctions).map {
            var alert = $0
            if alert.kind == .cgmAlert, alert.id == Self.graceEndingAlertId,
                let detail = Self.graceDetail(secondsLeft: graceSecondsLeft)
            {
                alert = PumpAlert(
                    id: alert.id, kind: alert.kind, title: alert.title, detail: detail,
                    isDismissable: alert.isDismissable, malfunctionCode: alert.malfunctionCode,
                    escalation: alert.escalation)
            }
            alert.remoteClear = RemoteClearing.decide(alert, classAnswer: classClears, unitAnswer: unitClears)
            return alert
        }
    }

    /// The grace period's time left in t:connect's two steps: about 2 hours from 35 minutes 1 second to
    /// 2 hours 5 minutes, about 30 minutes below that. Outside both, `nil`, and the alert keeps its own
    /// text (t:connect then shows nothing).
    static func graceDetail(secondsLeft: Int?) -> String? {
        switch secondsLeft {
        case (2101...7500)?: return "About 2 hours of the sensor's grace period are left."
        case (1...2100)?: return "About 30 minutes of the sensor's grace period are left."
        default: return nil
        }
    }

    /// TandemKit names an alert it knows; one it doesn't comes as "Alert N" with no detail, and a few of
    /// those get Tandem's own copy from `PumpAlertCopyOverlay`.
    static func alert(_ n: PumpNotification) -> PumpAlert {
        let kind = PumpAlertKind(rawValue: n.kind.rawValue) ?? .alert
        let copy = PumpAlertCopyOverlay.resolve(kind: kind, id: n.id, decodedTitle: n.title, decodedDetail: n.detail)
        return PumpAlert(id: n.id, kind: kind, title: copy.title, detail: copy.detail, isDismissable: n.dismissable)
    }

    /// The pump names a malfunction only by its bit in the malfunction status (pumpx2 decodes no other
    /// code), so that bit is the malfunction's code.
    static func malfunction(_ n: PumpNotification) -> PumpAlert {
        PumpAlert(
            id: n.id, kind: .alarm, title: n.title, detail: n.detail ?? "", isDismissable: false,
            malfunctionCode: n.id)
    }
}

/// How each reply the session reads changes `PumpState`. Every value keeps the pump's own measurement
/// time where the pump gives one, and the reply's arrival time where it doesn't. Nothing is modeled: a
/// value the pump didn't report stays as it was, and a reply that can't be trusted changes nothing.
enum PumpReadings {
    struct Context {
        let receivedAt: Date
        let anchor: PumpClockAnchor?
        /// The read plan of the pump that sent the reply: what its replies mean where models differ.
        var plan: PumpReadPlan = .tconnect
    }

    /// Applies `message` to `state` (and `alerts` and `basal`), returning the readings that changed.
    static func apply(
        _ message: any TandemMessages.Message, to state: inout PumpState, alerts: inout PumpAlertLists,
        basal: inout PumpBasalParts, context: Context
    ) -> Set<PumpState.Reading> {
        let at = context.receivedAt
        func observed<T: Sendable>(_ value: T, measuredAt: Date? = nil) -> Observed<T> {
            Observed(value, measuredAt: measuredAt ?? at, receivedAt: at)
        }
        let plan = context.plan
        alerts.plan = plan
        switch message {
        case let m as ControlIQIOBResponse:
            state.insulinOnBoard = observed(Double(displayedIOB(m)) / 1000)
            // t:connect shows the time left only for the Mudaliar model; for any other the reply's time
            // isn't the pump's.
            state.insulinActionTimeLeft = m.iobType == 0 ? observed(TimeInterval(m.timeRemainingSeconds)) : nil
            return [.insulinOnBoard, .insulinActionTimeLeft]

        case let m as BolusCalcDataSnapshotResponse:
            // The first byte is 0 when the pump acknowledges the request. Any other snapshot is no reading:
            // the last one stays, and the dose path sees the settings as not read for this attempt.
            guard m.isAck else { return [] }
            // The calculator's own reading, timed by the reply's reading time (byte 26): only a
            // reading the reply marks valid, at a time the anchor can place. An unknown age must never look
            // current, so without either it is no reading.
            let reading: BolusCalculatorSettings.Reading? = {
                guard isValidReading(status: m.readingStatusId, mgdl: m.glucoseReading), m.readingTimestamp > 0,
                    let anchor = context.anchor
                else { return nil }
                let outOfRange: GlucoseOutOfRange? =
                    switch EGVStatus(rawValue: m.readingStatusId) {
                    case .low: .low
                    case .high: .high
                    default: nil
                    }
                return .init(
                    mgdl: m.glucoseReading, measuredAt: anchor.date(forPumpTime: m.readingTimestamp),
                    outOfRange: outOfRange)
            }()
            let settings = BolusCalculatorSettings(
                carbRatio: m.carbRatioGramsPerUnit, correctionFactor: m.isf, targetMgdl: m.targetBg,
                maxBolusUnits: Double(m.maxBolusAmount) / 1000, insulinOnBoardUnits: Double(m.iob) / 1000,
                glucoseAutoFillAllowed: m.isAutopopAllowed, insulinRemainingUnits: Double(m.cartridgeRemainingInsulin),
                bolusedLastHourUnits: Double(m.maxBolusHourlyTotal) / 1000,
                tooManyBoluses: .init(hourlyLimit: m.maxBolusEventsExceeded, insulinOnBoard: m.maxIobEventsExceeded),
                carbEntryEnabled: m.carbEntryEnabled, reading: reading)
            state.bolusCalculator = observed(settings)
            return [.bolusCalculator]

        case let m as InsulinStatusResponse:
            state.reservoirUnits = observed(Double(m.currentInsulinAmount))
            // Byte 3, the level t:connect marks the cartridge low below.
            state.insulinLowThresholdUnits = observed(Double(m.insulinLowAmount))
            guard plan.cartridgeLow == .gauge else { return [.reservoirUnits, .insulinLowThresholdUnits] }
            // Byte 2, the gauge's own status, which Tandem's Mobi app takes "low" and "empty" from. A status it
            // doesn't name says nothing, so the last one goes rather than stand as current.
            state.cartridgeGauge = m.fillStatus.map { observed(Self.gauge($0)) }
            return [.reservoirUnits, .insulinLowThresholdUnits, .cartridgeGauge]

        case let m as CurrentBatteryV2Response:
            // Any value but 0 is on the charger, as Mobi reads the byte (t:connect doesn't read it).
            state.battery = observed(PumpBattery(percent: m.batteryPercent, isCharging: m.chargingStatus != 0))
            return [.battery]

        case let m as CurrentBatteryV1Response:
            state.battery = observed(PumpBattery(percent: m.batteryPercent, isCharging: nil))
            return [.battery]

        case let m as CurrentEGVGuiDataResponse:
            // Only a valid reading with a time the anchor can place. Without an anchor the reading's age
            // is unknown, and an unknown age must never look current.
            guard isValidReading(status: m.egvStatusId, mgdl: m.cgmReading), let anchor = context.anchor else {
                return []
            }
            let measured = anchor.date(forPumpTime: UInt32(truncatingIfNeeded: m.bgReadingTimestampSeconds))
            // The trend is the mirror's, kept for the same reading. A pump whose CGM notice reads no mirror
            // (a Mobi) shows a new reading with no arrow until the mirror is read again: the last arrow was
            // the earlier reading's. The same reading may be placed a moment apart once the pump's clock is read again.
            let sameReading =
                state.glucose.map {
                    abs($0.measuredAt.timeIntervalSince(measured)) < PumpState.sameReadingSlack
                } ?? false
            let trend = plan.notices == .mobi && !sameReading ? nil : state.glucose?.value.trend
            let outOfRange: GlucoseOutOfRange? =
                switch m.egvStatus {
                case .low: .low
                case .high: .high
                default: nil
                }
            state.glucose = observed(
                PumpGlucose(mgdl: m.cgmReading, trend: trend, outOfRange: outOfRange), measuredAt: measured)
            return [.glucose]

        case let m as HomeScreenMirrorResponse:
            // The CGM state is kept with or without a reading: it says why there's no number, and whether
            // the number there is may correct a dose.
            state.cgmDisplay = observed(PumpCGMDisplay(state: cgmState(m), checkBG: m.isCheckBG))
            // The basal icon says whether delivery is suspended or a temp rate runs, as t:connect's dashboard
            // takes it.
            // On a pump whose temp percent is keyed on the basal status's flags, the flags drop it instead.
            if plan.basal == .homeScreenMirror, m.basalStatusIcon != .tempRate { basal.tempPercent = nil }
            basal.icon = observed(m.basalStatusIcon)
            state.basalDeliveryState = basal.state
            state.statusIcons = observed(statusIcons(m))
            // The "+" t:connect shows before the cartridge's units. Tandem's Mobi app shows none: its low and
            // empty come from the cartridge gauge.
            var read: Set<PumpState.Reading> = [.cgmDisplay, .basalDeliveryState, .statusIcons]
            if plan.cartridgeLow == .threshold {
                state.insulinPlus = observed(m.remainingInsulinPlusIcon)
                read.insert(.insulinPlus)
            }
            // The pump's own trend icon is the trend. "No arrow" is a real answer: no trend, not flat.
            guard var glucose = state.glucose else { return read }
            glucose.value.trend = GlucoseTrend(rawValue: m.cgmTrendArrow)
            state.glucose = glucose
            return read.union([.glucose])

        case let m as CurrentBasalStatusResponse:
            basal.rate = observed(m.currentBasalUnitsPerHour)
            guard plan.basal == .basalStatusFlags, m.cargo.count >= CurrentBasalStatusResponse.props.size else {
                state.basalDeliveryState = basal.state
                return [.basalDeliveryState]
            }
            basal.flags = observed(m.basalModifiedBitmask)
            var read: Set<PumpState.Reading> = [.basalDeliveryState]
            // No temp rate: the last one's percent and end go, so the next one's are read again.
            if !PumpBasalFlags(m.basalModifiedBitmask).tempRate {
                basal.tempPercent = nil
                state.tempRate = observed(nil)
                read.insert(.tempRate)
            }
            state.basalDeliveryState = basal.state
            return read

        case let m as TempRateStatusResponse:
            // Read when the flags show a temp rate, and on a basal notice; a reply after the flags stopped
            // showing one says only that none runs.
            guard plan.basal == .basalStatusFlags, m.cargo.count >= TempRateStatusResponse.props.size else {
                return []
            }
            let percent = m.percentage
            let running = m.active && basal.flags.map { PumpBasalFlags($0.value).tempRate } != false
            let ends: Date? = {
                guard m.startTimeRaw > 0, let anchor = context.anchor else { return nil }
                return anchor.date(forPumpTime: m.startTimeRaw &+ m.durationSeconds)
            }()
            basal.tempPercent = observed(running ? percent : nil)
            state.tempRate = observed(running ? PumpTempRate(percent: percent, endsAt: ends) : nil)
            state.basalDeliveryState = basal.state
            return [.basalDeliveryState, .tempRate]

        case let m as TempRateResponse:
            // Read when the icon shows a temp rate; a reply after the icon stopped showing one is too late.
            guard basal.icon?.value == .tempRate else { return [] }
            basal.tempPercent = observed(m.active ? m.percentage : nil)
            state.basalDeliveryState = basal.state
            return [.basalDeliveryState]

        case let m as BasalLimitSettingsResponse:
            // A short reply reads as a limit of 0, which the delivery limits screen would show as the pump's.
            guard m.cargo.count >= BasalLimitSettingsResponse.props.size, m.basalLimit > 0 else { return [] }
            state.maxBasalUnitsPerHour = observed(m.basalLimitUnitsPerHour)
            return [.maxBasalUnitsPerHour]

        case let m as ControlIQInfoV2Response:
            // Too short a reply decodes as zeros: Control-IQ off with no activity, which closes the Exercise and
            // Sleep switches and the schedules on a value the pump never sent.
            guard m.cargo.count >= ControlIQInfoV2Response.props.size else { return [] }
            state.controlIQ = observed(
                ControlIQStatus(
                    isEnabled: m.closedLoopEnabled, activity: ControlIQActivity(rawMode: m.currentUserModeType)))
            // A short reply reads as no weight and no total, which the Control-IQ screen would show as the pump's.
            guard m.cargo.count >= ControlIQInfoV2Response.props.size else { return [.controlIQ] }
            state.controlIQSettings = observed(controlIQSettings(m))
            return [.controlIQ, .controlIQSettings]

        case let m as LoadStatusResponse:
            state.cartridge = observed(CartridgeLoadState(rawValue: m.loadStateId))
            return [.cartridge]

        case let m as CGMStatusResponse:
            state.cgmSessionActive = observed(m.sessionActive)
            state.cgmSessionRunning = PumpSession.sessionRuns(m.sessionState).map { observed($0) }
            state.cgmSessionTimes = observed(
                sessionTimes(m.sensorStartedTimestamp, m.lastCalibrationTimestamp, context))
            return [.cgmSessionActive, .cgmSessionRunning, .cgmSessionTimes]

        case let m as CGMStatusCResponse:
            // Form C: form B's fields at form B's offsets, with the warm-up after, read where Tandem's Mobi app
            // reads it. Its grace flag (byte 19) and time left (byte 14) mean what form B's do: t:connect reads
            // C for alert 32's time left at API 4.1 or later, and Tandem's Mobi app takes the grace text from
            // whichever of B and C it last read. So the routine read sets the grace period's end as B does.
            guard m.cargo.count >= CGMStatusCResponse.props.size else { return [] }
            state.cgmSessionActive = observed(m.sessionActive)
            state.cgmSessionRunning = PumpSession.sessionRuns(m.sessionState).map { observed($0) }
            state.cgmSessionTimes = observed(
                sessionTimes(m.sensorStartedTimestamp, m.lastCalibrationTimestamp, context))
            state.cgmSession = observed(
                PumpCGMSession(
                    sensor: PumpCGMSession.Sensor(id: m.cgmSensorTypeId),
                    secondsRemaining: m.sessionTimeRemainingSeconds, durationSeconds: m.sessionDurationSeconds,
                    gracePeriod: m.gracePeriod,
                    transmitterBattery: PumpCGMSession.TransmitterBattery(id: m.transmitterBatteryStatusId),
                    warmUpSecondsRemaining: m.remainingWarmupDurationSeconds))
            let read: Set<PumpState.Reading> = [.cgmSessionActive, .cgmSessionRunning, .cgmSessionTimes, .cgmSession]
            return read.union(
                setGrace(
                    m.gracePeriod, secondsLeft: m.sessionTimeRemainingSeconds, state: &state, alerts: &alerts, at: at))

        case let m as PumpFeaturesV2Response:
            // Only the secondary set's reply (index 6) carries the bit the plan decides from; status 0 is
            // the pump answering.
            guard m.cargo.count >= PumpFeaturesV2Response.props.size, m.status == 0,
                let warmUp = m.dynamicCGMWarmupSupported
            else { return [] }
            state.features = observed(warmUp ? [.dynamicCGMWarmUp] : [])
            return [.features]

        case let m as PumpGlobalsResponse:
            var read: Set<PumpState.Reading> = []
            // A short reply, or a step type the pump doesn't name, would show settings the pump doesn't have.
            if let settings = quickBolusSettings(m) {
                state.quickBolus = observed(settings)
                read.insert(.quickBolus)
            }
            // The pump's sounds, read only where faBolus sets them.
            if plan.notices == .mobi, let sounds = pumpSounds(m) {
                state.pumpSounds = observed(sounds)
                read.insert(.pumpSounds)
            }
            return read

        case let m as GlobalMaxBolusSettingsResponse:
            guard m.cargo.count >= GlobalMaxBolusSettingsResponse.props.size, m.maxBolus > 0 else { return [] }
            state.maxBolusUnits = observed(m.maxBolusUnits)
            return [.maxBolusUnits]

        case let m as LastBolusStatusV3Response:
            // The dashboard's last bolus on a pump whose plan reads it with the status. Only a finished record:
            // one stopping may not have its final amount, and status 0 is no record. A t:slim reads it only to
            // settle a bolus it sent, and history gives its dashboard the last bolus.
            guard plan.readsLastBolusWithStatus, m.standardBolusStatus == .finished, m.standardBolusId > 0,
                let anchor = context.anchor
            else { return [] }
            let entry = DoseEntry(
                startDate: anchor.date(forPumpTime: UInt32(truncatingIfNeeded: m.standardBolusTimestamp)),
                programmedUnits: Double(m.standardBolusRequestedVolume) / 1000,
                deliveredUnits: Double(m.standardBolusDeliveredVolume) / 1000,
                syncIdentifier: "\(m.standardBolusId)")
            state.lastBolus = observed(entry, measuredAt: entry.startDate)
            return [.lastBolus]

        case let m as TimeSinceResetResponse:
            guard plan.recordsPumpClock else { return [] }
            state.pumpTime = observed(m.currentTime)
            return [.pumpTime]

        case let m as SnoozeSettingsResponse:
            guard plan.notices == .mobi, let snooze = alertSnooze(m) else { return [] }
            state.alertSnooze = observed(snooze)
            return [.alertSnooze]

        case let m as HighestAamResponse:
            guard plan.readsMalfunctionCode, m.cargo.count >= HighestAamResponse.props.size else { return [] }
            let before = alerts.merged
            alerts.highestAam =
                PumpMalfunctionCopy.ignorableCodes.contains([m.aamId, m.faultId]) ? nil : (m.aamId, m.faultId)
            guard before != alerts.merged else { return [] }
            state.alerts = observed(alerts.merged)
            return [.alerts]

        case let m as CGMHardwareInfoResponse:
            var read: Set<PumpState.Reading> = []
            // Byte 16 is the CGM alerts' sound on a Mobi, as Tandem's Mobi app reads it, with or without a sensor;
            // what a t:slim sends there isn't known. A value it doesn't name, or too short a reply, says nothing.
            if plan.notices == .mobi, let sound = cgmAlertSound(m) {
                state.cgmAlertSound = observed(sound)
                read.insert(.cgmAlertSound)
            }
            let info = m.hardwareInfoString.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            guard !info.isEmpty else { return read }
            state.cgmHardwareInfo = observed(info)
            return read.union([.cgmHardwareInfo])

        case let m as CommonSoftwareInfoResponse:
            // Only a Mobi's layout is read: a t:slim answers with another, never asked for. The reply names its own
            // processor (byte 0); one too short for the layout, with no version, or naming a processor not asked
            // for says nothing, so a processor read before keeps its version.
            guard plan.notices == .mobi, case .mobi(let reply)? = SoftwareInfoReply(m, model: .mobi) else { return [] }
            let blank = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
            let version = reply.appSoftwareVersion.trimmingCharacters(in: blank)
            var software = state.pumpSoftware?.value ?? PumpSoftwareVersions()
            guard !version.isEmpty, software.set(version, mcuType: reply.mcuType) else { return [] }
            state.pumpSoftware = observed(software)
            return [.pumpSoftware]

        case let m as CurrentBolusStatusResponse:
            if m.isActive {
                let entry = DoseEntry(
                    startDate: at, programmedUnits: Double(m.requestedVolume) / 1000, syncIdentifier: "\(m.bolusId)")
                state.bolusState = observed(.inProgress(entry))
            } else {
                state.bolusState = observed(.noBolus)
            }
            return [.bolusState]

        case let m as LastBolusStatusV2Response:
            guard m.bolusId > 0, let anchor = context.anchor else { return [] }
            let entry = DoseEntry(
                startDate: anchor.date(forPumpTime: m.timestamp), programmedUnits: Double(m.requestedVolume) / 1000,
                deliveredUnits: m.deliveredUnits, syncIdentifier: "\(m.bolusId)")
            state.lastBolus = observed(entry, measuredAt: entry.startDate)
            return [.lastBolus]

        case let m as ApiVersionResponse:
            state.apiVersion = observed(PumpAPIVersion(major: m.majorVersion, minor: m.minorVersion))
            return [.apiVersion]

        case let m as AlertStatusResponse:
            return setAlerts(.alert, m.notifications, state: &state, alerts: &alerts, at: at)
        case let m as AlarmStatusResponse:
            return setAlerts(.alarm, m.notifications, state: &state, alerts: &alerts, at: at)
        case let m as CGMAlertStatusResponse:
            // A grace period's time left is read for this raising of alert 32: it goes when the alert does.
            if !m.notifications.contains(where: { $0.id == PumpAlertLists.graceEndingAlertId }) {
                alerts.graceEndsAt = nil
            }
            return setAlerts(.cgmAlert, m.notifications, state: &state, alerts: &alerts, at: at)

        case let m as CgmStatusV2Response:
            // Form B, read as t:connect reads it at API 3.2 or later in place of form A, and when alert 32 is
            // raised. Its first ten bytes are form A's.
            var read: Set<PumpState.Reading> = []
            if m.cargo.count >= CgmStatusV2Response.props.size {
                read = [.cgmSessionActive, .cgmSessionRunning, .cgmSessionTimes, .cgmSession]
                state.cgmSessionActive = observed(m.sessionActive)
                state.cgmSessionRunning = PumpSession.sessionRuns(m.sessionState).map { observed($0) }
                state.cgmSessionTimes = observed(
                    sessionTimes(m.sensorStartedTimestamp, m.lastCalibrationTimestamp, context))
                state.cgmSession = observed(
                    PumpCGMSession(
                        sensor: PumpCGMSession.Sensor(id: m.cgmSensorTypeId),
                        secondsRemaining: m.sessionTimeRemainingSeconds,
                        durationSeconds: m.sessionDurationSeconds, gracePeriod: m.gracePeriod,
                        transmitterBattery: PumpCGMSession.TransmitterBattery(id: m.transmitterBatteryStatusId)))
            }
            return read.union(
                setGrace(
                    m.gracePeriod, secondsLeft: m.sessionTimeRemainingSeconds, state: &state, alerts: &alerts, at: at))

        case let m as PumpSettingsResponse:
            // Too short a reply decodes as zeros; a low-insulin level of 0 is no setting.
            guard m.cargo.count >= PumpSettingsResponse.props.size, m.lowInsulinThreshold > 0 else { return [] }
            state.pumpSettings = observed(
                PumpUserSettings(
                    lowInsulinThresholdUnits: m.lowInsulinThreshold, autoOffEnabled: m.autoShutdownEnabled != 0,
                    autoOffHours: m.autoShutdownDuration))
            return [.pumpSettings]

        case let m as RemindersResponse:
            // Only read where faBolus sets reminders; too short a reply has none of its nine reminders.
            guard m.cargo.count >= RemindersResponse.props.size, m.reminders.count == 9 else { return [] }
            func reminder(_ r: RemindersResponse.Reminder) -> PumpReminders.Reminder {
                PumpReminders.Reminder(
                    enabled: r.enabled, frequency: Int(r.frequency), startMinute: r.startMinutes,
                    endMinute: r.endMinutes, days: r.activeDays)
            }
            state.reminders = observed(
                PumpReminders(
                    lowGlucose: reminder(m.reminders[0]), highGlucose: reminder(m.reminders[1]),
                    siteChange: reminder(m.reminders[2]), mealBolus: m.missedMealReminders.map(reminder),
                    afterBolus: reminder(m.reminders[7]), lowGlucoseMgdl: m.lowBGThreshold,
                    highGlucoseMgdl: m.highBGThreshold, siteChangeDays: m.siteChangeDays))
            return [.reminders]

        // The pump's CGM alerts, read only where faBolus sets them. TandemKit decodes too short a reply as zeros,
        // which would read as alerts turned off.
        case let m as CGMGlucoseAlertSettingsResponse:
            guard m.cargo.count >= CGMGlucoseAlertSettingsResponse.props.size else { return [] }
            state.cgmGlucoseAlerts = observed(
                PumpCGMGlucoseAlerts(
                    high: PumpCGMGlucoseAlert(
                        enabled: m.highGlucoseAlertEnabled != 0, thresholdMgdl: m.highGlucoseAlertThreshold,
                        repeatMinutes: m.highGlucoseRepeatDuration),
                    low: PumpCGMGlucoseAlert(
                        enabled: m.lowGlucoseAlertEnabled != 0, thresholdMgdl: m.lowGlucoseAlertThreshold,
                        repeatMinutes: m.lowGlucoseRepeatDuration)))
            return [.cgmGlucoseAlerts]

        case let m as CGMRateAlertSettingsResponse:
            guard m.cargo.count >= CGMRateAlertSettingsResponse.props.size else { return [] }
            state.cgmRateAlerts = observed(
                PumpCGMRateAlerts(
                    rise: PumpCGMRateAlert(enabled: m.riseRateEnabled != 0, mgdlPerMinute: m.riseRateThreshold),
                    fall: PumpCGMRateAlert(enabled: m.fallRateEnabled != 0, mgdlPerMinute: m.fallRateThreshold)))
            return [.cgmRateAlerts]

        case let m as CGMOORAlertSettingsResponse:
            guard m.cargo.count >= CGMOORAlertSettingsResponse.props.size else { return [] }
            state.cgmOutOfRangeAlert = observed(
                PumpCGMOutOfRangeAlert(
                    enabled: m.sensorTimeoutAlertEnabled != 0, minutes: m.sensorTimeoutAlertThreshold))
            return [.cgmOutOfRangeAlert]

        case let m as ControlIQSleepScheduleResponse:
            guard m.schedules.count == 4 else { return [] }
            state.sleepSchedules = observed(
                m.schedules.map {
                    ControlIQSleepSchedule(
                        enabled: $0.enabled, days: $0.activeDays, startMinutes: $0.startTime, endMinutes: $0.endTime)
                })
            return [.sleepSchedules]
        case let m as ReminderStatusResponse:
            return setAlerts(.reminder, m.notifications, state: &state, alerts: &alerts, at: at)
        case let m as MalfunctionBitmaskStatusResponse:
            let before = alerts.merged
            let previous = Set(alerts.malfunctions.map(\.id))
            alerts.malfunctions = m.notifications.map(PumpAlertLists.malfunction)
            alerts.clearedSinceMalfunctionRead = []
            if plan.filtersMalfunctionTwins {
                // A bit that is new and that no list read so far explains waits for every list to be read again.
                let now = Set(alerts.malfunctions.map(\.id))
                let explained = Set(PumpAlertKind.allCases.flatMap { alerts.byKind[$0] ?? [] }.map(\.id))
                let fresh = now.subtracting(previous).subtracting(explained)
                alerts.pendingMalfunctions = alerts.pendingMalfunctions.intersection(now).union(fresh)
                if !fresh.isEmpty { alerts.listsToReadForPending = Set(PumpAlertKind.allCases) }
                if alerts.pendingMalfunctions.isEmpty { alerts.releasePendingMalfunctions() }
            }
            // A code read for a malfunction that has gone says nothing about the next one.
            if !alerts.realMalfunctions.contains(where: { $0.id == alerts.highestAam?.id }) { alerts.highestAam = nil }
            state.alerts = observed(alerts.merged)
            return before == alerts.merged ? [] : [.alerts]

        default:
            return []
        }
    }

    /// The IOB the pump displays, by the model it reports (pumpx2's `getPumpDisplayedIOB`): Mudaliar for
    /// type 0, Swan 6-hour for type 1, and the larger of the two for a type it doesn't know, so an
    /// unknown model never subtracts less insulin than either implies.
    /// The pump's CGM alert icon as the state it shows.
    /// The mirror's bolus and status icons, as t:connect's dashboard draws them: the bolus icon shows a
    /// bolus or an automatic bolus running, the first status icon the transmitter, the second a
    /// calibration due. Any other id (a lock, hidden, unknown) shows nothing.
    static func statusIcons(_ m: HomeScreenMirrorResponse) -> PumpStatusIcons {
        let bolus: PumpStatusIcons.Bolus? =
            switch m.bolusStatusIcon {
            case .bolus: .bolus
            case .autoBolus: .autoBolus
            default: nil
            }
        let transmitter: PumpStatusIcons.Transmitter? =
            switch m.statusIcon0 {
            case .cgmTransmitter: .inRange
            case .cgmTransmitterOutOfRange: .outOfRange
            default: nil
            }
        return PumpStatusIcons(bolus: bolus, transmitter: transmitter, calibrationDue: m.statusIcon1 == .bloodDrop)
    }

    static func cgmState(_ m: HomeScreenMirrorResponse) -> PumpCGMState {
        guard let icon = m.cgmAlertIcon else { return .unknown(m.cgmAlertIconId) }
        if icon.isStartup { return .warmingUp }
        switch icon {
        case .noError: return .noError
        case .calibrate, .startupCalibrate, .checkmarkBloodDrop: return .calibrate
        case .errorHighWedge, .errorLowWedge: return .calibrationError
        case .replaceSensor: return .replaceSensor
        case .failedSensor: return .sensorFailed
        case .replaceTransmitter: return .replaceTransmitter
        case .restartSession: return .restartSensor
        case .outOfRange: return .outOfRange
        case .tripleDashes: return .noReading
        case .low: return .low
        case .high: return .high
        default: return .unknown(m.cgmAlertIconId)
        }
    }

    /// The CGM session's times, from CGM status A or B. A time of 0 is unset. Without an anchor a time can't
    /// be placed, and is left out rather than guessed.
    static func sessionTimes(_ started: Int, _ calibrated: Int, _ context: Context) -> PumpCGMSessionTimes {
        func place(_ pumpTime: Int) -> Date? {
            guard pumpTime > 0, let anchor = context.anchor else { return nil }
            return anchor.date(forPumpTime: UInt32(truncatingIfNeeded: pumpTime))
        }
        return PumpCGMSessionTimes(sensorStarted: place(started), lastCalibration: place(calibrated))
    }

    static func gauge(_ status: InsulinStatusResponse.FillStatus) -> CartridgeGauge {
        switch status {
        case .normal: return .normal
        case .plus: return .plus
        case .low: return .low
        case .empty: return .empty
        }
    }

    static func controlIQSettings(_ m: ControlIQInfoV2Response) -> ControlIQSettings {
        ControlIQSettings(
            enabled: m.closedLoopEnabled, weight: m.weight, weightUnitRaw: m.weightUnitRaw,
            totalDailyInsulin: m.totalDailyInsulinUnits)
    }

    /// The quick bolus settings in a whole PumpGlobals reply; nil for a short one or a step type other than units
    /// (0) and grams (1).
    static func quickBolusSettings(_ m: PumpGlobalsResponse) -> QuickBolusSettings? {
        guard m.cargo.count >= PumpGlobalsResponse.props.size,
            let increment = QuickBolusIncrement(rawValue: m.quickBolusEntryType)
        else { return nil }
        return QuickBolusSettings(
            enabled: m.quickBolusEnabled, increment: increment, unitsIncrementMilliunits: m.quickBolusIncrementUnits,
            carbsIncrementMilligrams: m.quickBolusIncrementCarbs)
    }

    /// The sounds in a whole PumpGlobals reply; nil for a short one, which TandemKit decodes as zeros and so would
    /// read as every sound a beep.
    static func pumpSounds(_ m: PumpGlobalsResponse) -> PumpSounds? {
        guard m.cargo.count >= PumpGlobalsResponse.props.size else { return nil }
        return PumpSounds(
            quickBolus: m.quickBolusAnnun, bolus: m.bolusAnnun, reminders: m.reminderAnnun, alerts: m.alertAnnun,
            alarms: m.alarmAnnun)
    }

    /// The CGM alerts' sound in CGMHardwareInfo's byte 16; nil for a short reply or a value the pump doesn't name.
    static func cgmAlertSound(_ m: CGMHardwareInfoResponse) -> PumpCGMSound? {
        m.cgmAnnunciationProfile.flatMap(PumpCGMSound.init(rawValue:))
    }

    /// The snooze in a whole snooze settings reply; nil for a short one.
    static func alertSnooze(_ m: SnoozeSettingsResponse) -> PumpAlertSnooze? {
        guard m.cargo.count >= SnoozeSettingsResponse.props.size else { return nil }
        return PumpAlertSnooze(enabled: m.enabled, minutes: m.minutes)
    }

    static func displayedIOB(_ m: ControlIQIOBResponse) -> UInt32 {
        switch m.iobType {
        case 0: return m.mudaliarIOB
        case 1: return m.swan6hrIOB
        default: return max(m.mudaliarIOB, m.swan6hrIOB)
        }
    }

    /// EGV status per pumpx2: 1 valid, 2 low, 3 high; 0 invalid and 4 unavailable carry no reading.
    static func isValidReading(status: Int, mgdl: Int) -> Bool {
        (1...3).contains(status) && mgdl > 0 && mgdl < 600
    }

    /// The grace period's time left from CGM status B or C (byte 14, with the grace flag at 19), for alert
    /// 32's text; a reply outside a grace period says nothing about it.
    private static func setGrace(
        _ gracePeriod: Bool, secondsLeft: Int, state: inout PumpState, alerts: inout PumpAlertLists, at: Date
    ) -> Set<PumpState.Reading> {
        alerts.graceEndsAt = gracePeriod ? at.addingTimeInterval(TimeInterval(secondsLeft)) : nil
        alerts.asOf = at
        // Only a change to the list (alert 32's time left) restamps it: status B or C is a routine read, and
        // the list is as old as its last alert read.
        let merged = alerts.merged
        guard let before = state.alerts?.value, before != merged else { return [] }
        state.alerts = Observed(merged, measuredAt: at, receivedAt: at)
        return [.alerts]
    }

    private static func setAlerts(
        _ kind: PumpAlertKind, _ notifications: [PumpNotification], state: inout PumpState,
        alerts: inout PumpAlertLists, at: Date
    ) -> Set<PumpState.Reading> {
        let before = alerts.merged
        let was = Set((alerts.byKind[kind] ?? []).map(\.id))
        alerts.byKind[kind] = notifications.map(PumpAlertLists.alert)
        if alerts.plan.filtersMalfunctionTwins {
            alerts.clearedSinceMalfunctionRead.formUnion(was.subtracting(notifications.map(\.id)))
            alerts.listsToReadForPending.remove(kind)
            if alerts.listsToReadForPending.isEmpty { alerts.releasePendingMalfunctions() }
        }
        alerts.asOf = at
        state.alerts = Observed(alerts.merged, measuredAt: at, receivedAt: at)
        return before == alerts.merged ? [] : [.alerts]
    }
}
