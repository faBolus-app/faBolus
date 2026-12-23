import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// A group of reads that come due together. Which reads each group holds follows the pump's read plan
/// (`PumpCapabilities.readPlan`): t:connect's for a t:slim, Tandem's Mobi app's for a Mobi.
enum ReadGroup: CaseIterable, Hashable {
    /// What a dose, a cancel and the display can't do without, read first on every connection and with
    /// the status reads after: the pump clock, the bolus in progress, the calculator settings, IOB and
    /// glucose. Read ahead of anything that might draw a probe's op-77, which stops untested reads for the
    /// rest of the connection.
    case essential
    /// The pump's notifications.
    case alerts
    /// What changes minute to minute: the home screen (glucose trend, Control-IQ state), the insulin
    /// left, battery and the cartridge, and the pump's malfunctions.
    case status
    /// What changes rarely: the calculator settings, basal, limits, Control-IQ, the CGM session, and the
    /// pump clock.
    case settings
    /// Once a connection: the CGM hardware string (the G6 transmitter ID, unverified).
    case cgmHardware
    /// Once a connection, after the settings: each processor's software, on a pump whose plan reads it.
    case software
    /// Once a connection, with the essential reads: the feature bits the read plan decides from (the CGM
    /// status form), on a pump whose plan reads them.
    case features
    /// What the user sets on the pump and rarely changes, which t:connect reads on each dashboard refresh and
    /// after Control-IQ's info: the pump settings (the low-insulin level, Auto-Off) and the Control-IQ Sleep
    /// schedules. Hourly here, and the schedules on Control-IQ's notices too.
    case userSettings
    /// History sync.
    case history
    /// Mobi's refresh each minute: the pump's clock (the history sync reads the log's status).
    case clock

    func reads(_ plan: PumpReadPlan) -> [any TandemMessages.Message] {
        switch self {
        case .essential:
            return [
                TimeSinceResetRequest(), CurrentBolusStatusRequest(), BolusCalcDataSnapshotRequest(),
                ControlIQIOBRequest(), CurrentEGVGuiDataRequest()
            ]
        case .alerts:
            return [
                AlertStatusRequest(), AlarmStatusRequest(), CGMAlertStatusRequest(), ReminderStatusRequest(),
                MalfunctionStatusRequest()
            ]
        case .status:
            switch plan.notices {
            case .tconnect:
                // Malfunctions too: t:connect reads none and treats their notice bit as reserved, so a t:slim
                // may never raise it.
                return [
                    HomeScreenMirrorRequest(), InsulinStatusRequest(), CurrentBatteryV2Request(),
                    LoadStatusRequest(), MalfunctionStatusRequest()
                ]
            case .mobi:
                // The home-screen mirror, as Tandem's Mobi app reads it on connecting and refreshing: the CGM's
                // state, the trend and the status icons. The suspended and temp-rate states come from the basal
                // status's flags, so it is read here at the status pace, and the last
                // bolus is read for the dashboard, which a pump with no screen shows nowhere else. PumpStatus too,
                // as Tandem's Mobi app reads it on connecting and refreshing: the baseline its notice is judged
                // against (`readAfterPumpStatus`).
                return [
                    HomeScreenMirrorRequest(), InsulinStatusRequest(), CurrentBatteryV2Request(), LoadStatusRequest(),
                    MalfunctionStatusRequest(), CurrentBasalStatusRequest(), LastBolusStatusV3Request(),
                    PumpStatusRequest()
                ]
            }
        case .settings:
            switch plan.notices {
            case .tconnect:
                return [
                    CurrentBasalStatusRequest(), BasalLimitSettingsRequest(), ControlIQInfoV2Request(),
                    CGMStatusRequest()
                ]
            case .mobi:
                // The CGM status goes as B or C (`onThisPump`), never A, as Tandem's Mobi app asks.
                return [
                    BasalLimitSettingsRequest(), GlobalMaxBolusSettingsRequest(), ControlIQInfoV2Request(),
                    CGMStatusRequest()
                ]
            }
        case .userSettings:
            switch plan.notices {
            case .tconnect: return [PumpSettingsRequest(), ControlIQSleepScheduleRequest()]
            // The snooze settings too, which a pump with no screen shows nowhere else.
            case .mobi: return [PumpSettingsRequest(), ControlIQSleepScheduleRequest(), SnoozeSettingsRequest()]
            }
        case .cgmHardware:
            // op-96: answered on P1 with no sensor. GetG6TransmitterHardwareInfo is never among the routine
            // reads: it drew op-77 and a dropped link on P1. It goes only on demand, for a G7's stored pairing
            // code (`readStoredG7PairingCode`).
            return [CGMHardwareInfoRequest()]
        case .software:
            switch plan.notices {
            // No t:slim is on record answering it.
            case .tconnect: return []
            // ARM, BLE and MSP, as Tandem's Mobi app asks for them on every connection. A real Mobi is on record
            // answering it; one it refuses is recorded as such by the link and not asked again.
            case .mobi: return PumpSoftwareVersions.mcuTypes.map { CommonSoftwareInfoRequest(mcuType: $0) }
            }
        case .features:
            // The secondary feature set (index 6), which Tandem's Mobi app reads on every connection for its
            // CGM status form.
            return plan.readsSecondaryFeatures ? [PumpFeaturesV2Request(input: 6)] : []
        case .history:
            return []
        case .clock:
            return [TimeSinceResetRequest()]
        }
    }

    var priority: PumpSession.Priority {
        switch self {
        case .essential, .features: return .essential
        case .alerts: return .alerts
        case .status: return .status
        case .settings, .cgmHardware, .software, .userSettings: return .settings
        case .history, .clock: return .history
        }
    }
}

/// The reads a qualifying-event notice brings, bit by bit, as the pump's read plan names them.
///
/// t:connect's table, limited to the reads faBolus already sends: t:connect also reads ProfileStatus, LastBG,
/// ExtendedBolusStatus, LastBolusStatus and the Basal-IQ and sleep settings, which faBolus neither reads nor
/// shows. The bit values are confirmed; whether a t:slim raises each bit on every change is not.
///
/// Tandem's Mobi app's table, limited the same way: the home-screen mirror only on its home-screen bit, no IOB
/// on Control-IQ's bit, no glucose on a resume, and reads for the malfunction, global-settings and
/// pumping-status bits t:connect ignores. The global-settings bit also reads PumpGlobals, as pumpX2 does and
/// Tandem's Mobi app doesn't.
enum NoticeReads {
    private static let iob: any TandemMessages.Message = ControlIQIOBRequest()
    private static let tconnect: [(QualifyingEvent, [any TandemMessages.Message])] = [
        (.alert, [AlertStatusRequest()]),
        (.alarm, [AlarmStatusRequest()]),
        (.reminder, [ReminderStatusRequest()]),
        (.cgmAlert, [CGMAlertStatusRequest()]),
        // t:connect has no read for this bit; faBolus reads the malfunctions it shows.
        (.malfunction, [MalfunctionStatusRequest()]),
        (
            .homeScreenChange,
            [
                CurrentBasalStatusRequest(), CurrentEGVGuiDataRequest(), HomeScreenMirrorRequest(),
                ControlIQInfoV2Request()
            ]
        ),
        (.pumpSuspend, [InsulinStatusRequest(), iob]),
        (.pumpResume, [InsulinStatusRequest(), iob, CurrentEGVGuiDataRequest()]),
        (.timeChange, [iob, CGMStatusRequest(), TimeSinceResetRequest()]),
        (.basalChange, [iob, HomeScreenMirrorRequest(), CurrentBasalStatusRequest(), TempRateRequest()]),
        (.bolusChange, [CurrentBolusStatusRequest()]),
        (.iobChange, [iob]),
        (
            .cgmChange,
            [CGMStatusRequest(), CurrentEGVGuiDataRequest(), HomeScreenMirrorRequest(), TimeSinceResetRequest()]
        ),
        (.battery, [CurrentBatteryV2Request()]),
        // faBolus also reads the cartridge state, which t:connect doesn't.
        (.remainingInsulin, [InsulinStatusRequest(), LoadStatusRequest()]),
        (.controlIQInfo, [iob, ControlIQInfoV2Request(), ControlIQSleepScheduleRequest()]),
        // Mobi's read for this bit.
        (.controlIQSleep, [ControlIQSleepScheduleRequest()])
    ]
    private static let mobi: [(QualifyingEvent, [any TandemMessages.Message])] = [
        (.alert, [AlertStatusRequest()]),
        (.alarm, [AlarmStatusRequest()]),
        (.reminder, [ReminderStatusRequest()]),
        (.cgmAlert, [CGMAlertStatusRequest()]),
        (.malfunction, [MalfunctionStatusRequest()]),
        // The new reading, then the mirror, which alone carries its arrow: a new reading keeps no arrow from an
        // older one, and without the mirror here a reading whose notice raises no home-screen bit would show no
        // arrow, on the phone, the watch and the Live Activity, until the next one that does. Tandem's Mobi app
        // reads the mirror on the home-screen bit only; this one more read is faBolus's. The read queue sends a
        // mirror once when a notice raises both bits.
        (.cgmChange, [CurrentEGVGuiDataRequest(), CGMStatusRequest(), HomeScreenMirrorRequest()]),
        // The mirror alone, as Tandem's Mobi app reads it on this bit.
        (.homeScreenChange, [HomeScreenMirrorRequest()]),
        // The basal status too, which Tandem's Mobi app leaves to the basal bit: on a pump with no screen the
        // suspended state is shown from it, and a basal notice lost in a drop is never sent again.
        (.pumpSuspend, [InsulinStatusRequest(), iob, CurrentBasalStatusRequest()]),
        (.pumpResume, [InsulinStatusRequest(), iob, CurrentBasalStatusRequest()]),
        (.timeChange, [iob, TimeSinceResetRequest()]),
        // TempRateStatus too, read once the basal status's flags show a temp rate (`readAfterBasalFlags`).
        (.basalChange, [iob, CurrentBasalStatusRequest()]),
        // The last bolus too, which faBolus shows on the dashboard of a pump with no screen.
        (.bolusChange, [CurrentBolusStatusRequest(), LastBolusStatusV3Request()]),
        (.iobChange, [iob]),
        (.battery, [CurrentBatteryV2Request()]),
        (.remainingInsulin, [InsulinStatusRequest()]),
        (.controlIQInfo, [ControlIQInfoV2Request()]),
        (.controlIQSleep, [ControlIQSleepScheduleRequest()]),
        // Global settings: the max bolus and the basal limit, and PumpGlobals for the quick bolus settings, which
        // pumpX2 reads on this bit and Tandem's Mobi app doesn't, so a change made elsewhere reaches the screen
        // showing them. Its localization read isn't sent: faBolus shows nothing from it.
        (
            .globalPumpSettings,
            [GlobalMaxBolusSettingsRequest(), BasalLimitSettingsRequest(), PumpGlobalsRequest()]
        ),
        // PumpStatus, as Tandem's Mobi app reads it; a change in what it says is delivering reads the states
        // faBolus shows from their own reads (`readAfterPumpStatus`).
        (.pumpingStatus, [PumpStatusRequest()]),
        // The Mobi's snooze settings, read on its snooze bit as Tandem's Mobi app reads them.
        (.snoozeStatus, [SnoozeSettingsRequest()])
    ]
    private static let alertBits: QualifyingEvent = [.alert, .alarm, .reminder, .cgmAlert, .malfunction]
    /// The notices after which history is synced: Mobi's (a bolus, basal, extended bolus, BG, CGM reading
    /// or clock change), and a suspend or resume, which Mobi leaves to the basal notice.
    static let historyBits: QualifyingEvent = [
        .bolusChange, .basalChange, .extendedBolusChange, .bg, .cgmChange, .timeChange, .pumpSuspend, .pumpResume
    ]

    static func table(_ plan: PumpReadPlan) -> [(QualifyingEvent, [any TandemMessages.Message])] {
        switch plan.notices {
        case .tconnect: return tconnect
        case .mobi: return mobi
        }
    }

    static func reads(
        for events: QualifyingEvent, plan: PumpReadPlan = .tconnect
    ) -> [(any TandemMessages.Message, PumpSession.Priority)] {
        var seen: Set<MessageKey> = []
        var reads: [(any TandemMessages.Message, PumpSession.Priority)] = []
        for (bit, messages) in table(plan) where events.contains(bit) {
            for message in messages where seen.insert(MessageKey(message)).inserted {
                reads.append((message, alertBits.contains(bit) ? .alerts : .status))
            }
        }
        return reads
    }
}

/// What a dose needs from the session: the pump's state with its calculator inputs freshly asked for,
/// and the ledger's view, captured together.
public struct DosePreparation: Sendable {
    /// The pump's state after the refresh. Merge a backup CGM source into it with `GlucoseArbiter`.
    public let pump: PumpState
    /// When the refresh was asked for. A reading received before it doesn't count as read for this dose.
    public let inputsRequestedAt: Date
    public let lastDeliveryAt: Date?
    /// Who sent the last bolus (its ledger peer ID).
    public let lastDeliveryPeerId: String?
    public let ledger: RemoteBolusLedger
    public let bolusBlock: BolusBlock?
    public let freshness: FreshnessThresholds
    public let now: Date

    /// The composer's context, from this preparation.
    /// - Parameter pump: the state after `GlucoseArbiter.merge`, or `self.pump` when there's no backup.
    public func context(
        pump: PumpState? = nil, access: AccessPolicy.AccessContext, remoteSizeLimitUnits: Double?,
        oddCarbs: OddCarbs?
    ) -> DoseContext {
        var context = DoseContext(
            pump: pump ?? self.pump, access: access, bolusBlock: bolusBlock, inputsRequestedAt: inputsRequestedAt,
            lastDeliveryAt: lastDeliveryAt, lastDeliveryPeerId: lastDeliveryPeerId,
            remoteSizeLimitUnits: remoteSizeLimitUnits, oddCarbs: oddCarbs, freshness: freshness, now: now)
        context.extendedBolusRunning = ledger.extendedInFlight
        return context
    }
}

extension PumpSession {
    /// Asks the pump for the calculator inputs and glucose for a dose about to be composed, and returns
    /// them with the ledger. A read that fails leaves the older value, which the composer then treats as
    /// not read for this dose.
    public func prepareDose() async -> DosePreparation {
        followPhoneClock()
        let askedAt = uptime()
        let askedClock = clock()
        preparingDose += 1
        defer { preparingDose -= 1 }
        // A profile write out now may change what the dose is composed from: its inputs are read once it ends.
        await profileWriteSettled()
        if state.link.isConnected {
            for read: any TandemMessages.Message in [
                BolusCalcDataSnapshotRequest(), ControlIQIOBRequest(), CurrentEGVGuiDataRequest(),
                HomeScreenMirrorRequest()
            ]
            where readsOnThisPump(read)
                && (!(read is HomeScreenMirrorRequest) || readPlan.correctionCheck == .homeScreenMirror)
            {
                // The mirror only where it checks the reading: Tandem's Mobi app reads none for a dose.
                _ = await exchange(read, priority: .doseInputs)
            }
            // The CGM read brought a newer reading than the snapshot carries: the dose corrects from the
            // snapshot's reading, so it's read again now rather than after the dose.
            if snapshotLagsReading() {
                snapshotReadForReading = state.glucose?.measuredAt
                _ = await exchange(BolusCalcDataSnapshotRequest(), priority: .doseInputs)
            }
        }
        // When the reads were asked for, on the phone's clock as it reads now: the reads can wait minutes, and
        // a phone clock set meanwhile moves the readings' stamps, so this moves with them. A reading from
        // before the ask then never counts as read for this dose, whichever way the clock was set. A move
        // smaller than a set (drift, a small network correction) moves no stamp, and so doesn't move this.
        followPhoneClock()
        let sinceAsk = clock().addingTimeInterval(-uptime().timeIntervalSince(askedAt))
        let requestedAt =
            abs(sinceAsk.timeIntervalSince(askedClock)) < SessionClock.stepTolerance ? askedClock : sinceAsk
        return DosePreparation(
            pump: state, inputsRequestedAt: requestedAt, lastDeliveryAt: lastDeliveryAt,
            lastDeliveryPeerId: lastDelivery?.peerId, ledger: await ledger.ledger,
            bolusBlock: await ledger.block, freshness: freshness, now: clock())
    }

    /// The phone's bolus screen opened. t:connect then sends UserInteraction (at API 3.0 or later, as the
    /// capabilities say), which resets the pump's inactivity timer. A signed write that changes no delivery, sent behind any dose
    /// step and waited on by nothing. Not sent while this pump's class is suspected of rejecting it: a
    /// rejection can draw op-77 and drop the link just as a dose's input reads are about to go.
    public func bolusScreenOpened() async {
        guard state.link.isConnected, identityTrusted, connectionCapabilities?.sendsUserInteractionOnBolusScreen == true
        else { return }
        let write = UserInteractionRequest()
        guard !isSuspected(write) else { return }
        _ = await exchange(write, allowing: .settings, priority: .user)
    }

    /// The app came to the foreground. On a pump whose capabilities say so, Tandem's Mobi app then sends
    /// UserInteraction if the pump is connected, which resets the pump's inactivity (Auto-Off) timer, and once
    /// the pump takes it acknowledges an Auto-Off alert that is showing: the user is plainly there. Not again on
    /// a reconnect while the app stays in the foreground, as Tandem's app does. Not again within a minute of the
    /// last, like the foreground's alert read: the app goes in and out of the foreground many times a minute
    /// (Notification Center, Control Center, the app switcher), and each is a signed exchange the pump's battery
    /// pays for, while its Auto-Off timer counts in hours.
    func foregroundInteraction() {
        guard state.link.isConnected, identityTrusted, connectionCapabilities?.sendsUserInteractionOnForeground == true
        else { return }
        if let last = lastForegroundInteraction, uptime().timeIntervalSince(last) < Self.foregroundAlertReadGap {
            return
        }
        lastForegroundInteraction = uptime()
        Task { await self.sendUserInteraction(acknowledgingAutoOff: true) }
    }

    /// The user acted on a remote on purpose: opened the watch app, tapped it or pressed a button. Staying open
    /// or refreshing never counts. On a pump whose capabilities say so it is an interaction with the pump like
    /// the phone's foreground, at most once a minute, but it never acknowledges an Auto-Off alert: a remote
    /// clears that alert only when the user dismisses it there.
    public func remoteUserInteraction() async {
        guard state.link.isConnected, identityTrusted, connectionCapabilities?.sendsUserInteractionOnForeground == true
        else { return }
        if let last = lastRemoteInteraction, uptime().timeIntervalSince(last) < Self.remoteInteractionGap { return }
        lastRemoteInteraction = uptime()
        await sendUserInteraction(acknowledgingAutoOff: false)
    }

    /// The least time between two UserInteractions for a remote's actions: each is a signed exchange the pump's
    /// battery pays for, and its Auto-Off timer counts in hours.
    static let remoteInteractionGap: TimeInterval = 60

    /// The id of the pump's Auto-Off alert in its alert list.
    static let autoOffAlertId = AlertStatusResponse.identifiers.first { $0.value.constant == "AUTO_OFF_ALERT" }?.key

    /// Sends UserInteraction, a signed write that changes no delivery; true when the pump took it. Not sent
    /// while this pump's class is suspected of rejecting it. With `acknowledgingAutoOff`, an Auto-Off alert
    /// showing is then acknowledged to the pump, as Tandem's Mobi app does after a successful send.
    @discardableResult
    func sendUserInteraction(acknowledgingAutoOff: Bool) async -> Bool {
        let write = UserInteractionRequest()
        guard !isSuspected(write) else { return false }
        guard case .reply(let reply) = await exchange(write, allowing: .settings, priority: .user),
            (reply.message as? UserInteractionResponse)?.status == 0
        else { return false }
        if acknowledgingAutoOff, let id = Self.autoOffAlertId,
            let autoOff = state.alerts?.value.first(where: { $0.kind == .alert && $0.id == id && !$0.isMalfunction })
        {
            _ = await dismiss(autoOff)
        }
        return true
    }

    /// Reads the pump's bolus in progress, an extended bolus's later part, its last bolus (both halves) and IOB
    /// now, for the user to compare with an unknown outcome before they clear its block on a pump with no
    /// screen. `nil` unless all answered on this connection, so a review never shows an older reading as just
    /// read, nor misses a bolus still running.
    ///
    /// - Parameter readingExtended: an outcome under review is an extended bolus, whose later part only
    ///   ExtendedBolusStatus names. A bolus all now can't be in a later part, so its review doesn't need that
    ///   read (one a pump may refuse with op-77).
    public func readForUnknownOutcomeReview(readingExtended: Bool = true) async -> PumpRecordsReview? {
        guard state.link.isConnected, identityTrusted, connectionCapabilities?.lastBolusForm == .c else { return nil }
        let asked = clock()
        // What runs first, as the reconcile reads it: a bolus that ends between the reads is then in the record.
        guard case .reply(let currentReply) = await exchange(CurrentBolusStatusRequest(), priority: .user),
            let current = currentReply.message as? CurrentBolusStatusResponse,
            current.cargo.count >= CurrentBolusStatusResponse.props.size
        else { return nil }
        // Any status but "none" names a bolus that may run, a status not on record included.
        var running: Set<Int> = []
        if current.statusId != 0 { running.insert(current.bolusId) }
        if readingExtended {
            guard case .reply(let extendedReply) = await exchange(ExtendedBolusStatusRequest(), priority: .user),
                let extended = extendedReply.message as? ExtendedBolusStatusResponse,
                extended.cargo.count >= ExtendedBolusStatusResponse.props.size
            else { return nil }
            if extended.bolusStatus != 0 { running.insert(extended.bolusId) }
        }
        guard case .reply(let lastReply) = await exchange(LastBolusStatusV3Request(), priority: .user),
            let last = lastReply.message as? LastBolusStatusV3Response,
            last.cargo.count >= LastBolusStatusV3Response.props.size,
            case .reply = await exchange(ControlIQIOBRequest(), priority: .user),
            let iob = state.insulinOnBoard, iob.receivedAt >= asked, iob.value.isFinite
        else { return nil }
        // The record's bolus as the readings took it from this reply, when it was a finished one; none when the
        // pump has no finished bolus. A finished one the readings couldn't take (no pump-clock anchor yet) is no
        // review: "none" would be false.
        var lastBolus: DoseEntry?
        if last.standardBolusStatus == .finished {
            guard let taken = state.lastBolus, taken.receivedAt >= asked,
                taken.value.syncIdentifier == "\(last.standardBolusId)"
            else { return nil }
            lastBolus = taken.value
        }
        // The extended half, taken from the reply itself; finished with no pump-clock anchor to date it, no review.
        var lastExtended: DoseEntry?
        if LastBolusStatusV3Response.BolusStatus(rawValue: last.extendedBolusStatusId) == .finished {
            guard let anchor else { return nil }
            let ended = anchor.date(forPumpTime: UInt32(truncatingIfNeeded: last.extendedBolusTimestamp))
            lastExtended = DoseEntry(
                startDate: ended.addingTimeInterval(-TimeInterval(last.extendedBolusDuration)), endDate: ended,
                programmedUnits: Double(last.extendedBolusRequestedVolume) / 1000,
                deliveredUnits: Double(last.extendedBolusDeliveredVolume) / 1000,
                syncIdentifier: "\(last.extendedBolusId)")
        }
        return PumpRecordsReview(
            lastBolus: lastBolus, lastExtendedBolus: lastExtended, insulinOnBoardUnits: iob.value,
            runningBolusIds: running, readAt: clock())
    }

    /// Reads the pump's CGM glucose now, ahead of the routine schedule.
    public func refreshGlucose() async {
        guard state.link.isConnected else { return }
        _ = await exchange(CurrentEGVGuiDataRequest(), priority: .user)
        if readsOnThisPump(HomeScreenMirrorRequest()) { _ = await exchange(HomeScreenMirrorRequest(), priority: .user) }
    }

    /// The read plan of the pump on this connection, or of the paired model while none is ready, so a reply
    /// handled around a drop is read as that pump's.
    var readPlan: PumpReadPlan { connectionCapabilities?.readPlan ?? state.capabilities.readPlan }

    /// Whether `read` is one this pump's read plan sends: a pump whose plan doesn't read the home-screen
    /// mirror is never sent one.
    func readsOnThisPump(_ read: any TandemMessages.Message) -> Bool {
        !(read is HomeScreenMirrorRequest) || readPlan.readsHomeScreenMirror
    }

    // MARK: - The tick

    var tickInterval: TimeInterval {
        // An extended bolus's later part (`trackedLater`), polled every half minute for up to hours, doesn't
        // need the busy pace.
        tracked != nil || page != nil || delivery != nil ? config.busyTick : config.idleTick
    }

    /// Does whatever has come due by the clock: routine reads, a delivering bolus's status, a history page
    /// that went quiet, a history sync or an unknown outcome's search. Cheap when nothing is due, so it runs
    /// after every link event as well as on the timer; a suspended app catches up on its next one.
    public func tick() {
        followPhoneClock()
        let now = uptime()
        resumeLinkWaiters()
        resumeQueue()
        historyTick(now: now)
        ledgerSaveTick(now: now)
        // Before the link check: a drop takes the list reads a pending malfunction waits for with it, and the
        // wait mustn't hide a real malfunction while the link is down.
        releasePendingMalfunctions(now: now)
        guard state.link.isConnected, identity != nil else { return }
        deliveryTick(now: now)
        profileTick(now: now)
        profileSlotsTick()
        clockTick(now: now)
        bolusEndRereadTick(now: now)
        for group in Self.timedGroups where isDue(group, now: now) {
            schedule(group, now: now)
        }
        readArrowForNewReading()
        // A sync whose page request would be held while a bolus is followed stays due until that ends.
        if isDue(.history, now: now), !historyBusy, onceThisConnection.contains(.settings), !historyPausedForBattery(),
            !historyPagesHeld
        {
            due[.history] = now.addingTimeInterval(config.historySyncInterval)
            Task { await self.syncHistory() }
        }
        // Left in place while a search runs, so one asked for meanwhile (a bolus that just became unknown)
        // runs as soon as it ends. `reconciling` is set here, before any suspension.
        if let at = nextReconcileAt, now >= at, !reconciling, onceThisConnection.contains(.settings) {
            nextReconcileAt = nil
            reconciling = true
            Task { await self.reconcileUnknownOutcomes() }
        }
    }

    /// The read groups the tick schedules as they come due, in this order.
    private static let timedGroups: [ReadGroup] = [
        .essential, .features, .alerts, .status, .settings, .cgmHardware, .software, .userSettings, .clock
    ]

    private func isDue(_ group: ReadGroup, now: Uptime) -> Bool {
        if group == .features { return !onceThisConnection.contains(.features) }
        if group == .cgmHardware || group == .software {
            return !onceThisConnection.contains(group) && onceThisConnection.contains(.settings)
        }
        // After the settings, like the hardware string, so it never holds up what the screens need.
        if group == .userSettings, !onceThisConnection.contains(.settings) { return false }
        if group == .userSettings, !onceThisConnection.contains(.userSettings) { return true }
        if let at = due[group], now >= at { return true }
        // While a bolus goes, the faster interval counts from the group's last read.
        guard bolusUnderway, let fast = intervalWhileBolusing(group), let last = lastScheduled[group] else {
            return false
        }
        return now >= last.addingTimeInterval(fast)
    }

    /// A bolus the phone is delivering or following, or one the pump reported going on this connection.
    var bolusUnderway: Bool { delivery != nil || followingBolus || activeBolusThisConnection != nil }

    /// How long after a read the group is read again, if on a timer at all. Alerts aren't: their notices
    /// bring them (on connecting, a dismiss, a bolus, the foreground and a notification in the pump's log
    /// read them too, and the kinds showing are read with the status: `readShowingAlerts`).
    private func routineInterval(_ group: ReadGroup) -> TimeInterval? {
        switch group {
        case .essential, .status: config.statusInterval
        case .settings: config.settingsInterval
        case .userSettings: config.userSettingsInterval
        case .clock: config.clockInterval
        case .alerts, .cgmHardware, .software, .features, .history: nil
        }
    }

    private func intervalWhileBolusing(_ group: ReadGroup) -> TimeInterval? {
        switch group {
        case .alerts: config.alertIntervalWhileBolusing
        case .essential, .status: config.statusIntervalWhileBolusing
        case .settings, .cgmHardware, .software, .features, .userSettings, .clock, .history: nil
        }
    }

    /// The read sent for `read` on this pump: the CGM status in the form the capabilities name, unless this
    /// pump's class is suspected of rejecting it or it is resting after going unanswered. A t:slim then falls
    /// back from B to A, as t:connect's table allows; a Mobi falls back from C to B and never to A, which
    /// Tandem's Mobi app never sends. Where a t:slim's capabilities name C, faBolus doesn't read it, so form A
    /// stays.
    func onThisPump(_ read: any TandemMessages.Message, now: Uptime) -> any TandemMessages.Message {
        guard read is CGMStatusRequest, let capabilities = connectionCapabilities else { return read }
        let mobiPlan = capabilities.readPlan.notices == .mobi
        func usable(_ form: any TandemMessages.Message) -> Bool {
            !isSuspected(form) && !restingAfterNoAnswer(form, now: now)
        }
        let b = CgmStatusV2Request()
        switch capabilities.cgmStatusForm {
        case .c where mobiPlan:
            let c = CGMStatusCRequest()
            return usable(c) ? c : b
        case .b:
            return usable(b) || mobiPlan ? b : read
        case .a, .c:
            return mobiPlan ? b : read
        }
    }

    private func schedule(_ group: ReadGroup, now: Uptime) {
        onceThisConnection.insert(group)
        lastScheduled[group] = now
        due[group] = routineInterval(group).map { now.addingTimeInterval($0) }
        // A clear still being judged is decided by a read of its kind after the settle (`trialCheck`).
        if group == .alerts, let trial = pendingTrial, trial.decideAfter > now { due[group] = trial.decideAfter }
        // A read already waiting isn't queued twice, nor one resting after the pump left it unanswered. While a
        // bolus is followed its own polls read its status every second, so the routine copy would only take a
        // poll's turn on the wire. Reads of one opcode that ask for different things (their cargo differs) are
        // different reads.
        for read in group.reads(readPlan).map({ onThisPump($0, now: now) })
        where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) && $0.message.cargo == read.cargo })
            && !restingAfterNoAnswer(read, now: now) && !(followingBolus && read is CurrentBolusStatusRequest)
        {
            // A read this pump's class is suspected of rejecting goes last, after everything else.
            enqueue([read], priority: isSuspected(read) ? .probe : group.priority)
        }
        if group == .status { readShowingAlerts(now: now) }
        // Pump information shows only this connection's answers: a processor that doesn't answer now shows no
        // version, not an earlier connection's under this connection's time.
        if group == .software, state.pumpSoftware != nil {
            state.pumpSoftware = nil
            emitReadings([.pumpSoftware])
        }
    }

    /// With the status reads, the lists of the notifications the phone holds showing are read again, so one
    /// cleared on the pump goes from the phone, the watch and the Live Activity within the status interval,
    /// even if the pump raises no notice for a clear and its log isn't synced (`notificationRecordsSeen`).
    /// Only the kinds showing: a new notification comes with its notice or its record in the log, and
    /// nothing is read while none shows. Malfunctions are among the status reads already.
    func readShowingAlerts(now: Uptime) {
        let showing = Set((state.alerts?.value ?? []).filter { !$0.isMalfunction }.map(\.kind))
        for kind in PumpAlertKind.allCases where showing.contains(kind) {
            let read = Self.statusRead(for: kind)
            guard !queue.contains(where: { MessageKey($0.message) == MessageKey(read) }),
                !restingAfterNoAnswer(read, now: now)
            else { continue }
            enqueue([read], priority: isSuspected(read) ? .probe : .alerts)
        }
    }
}
