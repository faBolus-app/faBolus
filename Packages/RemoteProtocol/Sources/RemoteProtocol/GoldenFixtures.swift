import Foundation

/// The golden messages. Each is written to `contract/fixtures/<name>.json` from these values, and every
/// remote's tests decode or produce exactly those files, so both sides test real messages rather than field
/// names.
public enum GoldenFixtures {
    public struct Fixture: Sendable {
        public var name: String
        public var wire: WireValue
        /// The typed message, for the version 2 fixtures.
        public var message: RemoteMessage?
    }

    /// 2026-11-01 12:00:00 UTC.
    public static let now = 1_793_534_400

    public static let config = WatchConfig(
        bolusEnabled: true, readOnly: false, defaultBolusMode: .carbs, unitsStepMilliunits: 50, carbStepGrams: 5,
        screenOrder: [.glance, .alerts, .history, .details], defaultScreen: .glance,
        detailsOrder: [
            .iob, .reservoir, .battery, .cgm, .lastBolus, .carbRatio, .isf, .target, .maxBolus, .alerts, .version
        ],
        chartHours: [3, 6, 12, 24], complicationSlots: [.iob, .reservoir, .battery], complicationLabels: false,
        glucoseUnit: .mgdl, glucoseStaleMinutes: 6, iobStaleMinutes: 5, therapyStaleMinutes: 15,
        pumpStatusStaleMinutes: 15, glucoseHideDelayMinutes: nil,
        glucoseIncludableMinutes: 15, plotFloorMgdl: 40,
        plotCeilingMgdl: 300)

    /// The same config drawing the chart as a line, the one style written on the wire.
    public static let configLine: WatchConfig = {
        var c = config
        c.plotStyle = .line
        return c
    }()

    /// The same config with the correction question answered yes for the user, the one value written.
    public static let configAutoCorrection: WatchConfig = {
        var c = config
        c.autoAcceptCorrection = true
        return c
    }()

    /// The same config with the watch's "phone can't hear the watch" notice muted, the one value written.
    public static let configMuteOneWay: WatchConfig = {
        var c = config
        c.muteOneWayNotice = true
        return c
    }()

    /// The same config with the remote making sure of its user before a bolus, the one value written.
    public static let configCheckWearer: WatchConfig = {
        var c = config
        c.checkWearer = true
        return c
    }()

    /// The same config with its Details rows the user's own: the alert count moved up, the app's version removed.
    public static let configDetailRows: WatchConfig = {
        var c = config
        c.detailsOrder = [.iob, .alerts, .maxBasal]
        return c
    }()

    /// The same config with the clock screen's places the user's own: icons, values, a line, and the date removed.
    public static let configClock: WatchConfig = {
        var c = config
        c.clock = ClockScreen(
            places: [
                .left: .init(.reservoir, .icon), .right: .init(.battery, .both), .topLeft: .init(.watchBattery, .value),
                .bottomRight: .init(.controlIQ, .bareIcon), .bottom: .init(.lastBolusTime, .plain)
            ], reservoirFullMilliunits: 300_000, plainColors: true, settingsStaleMinutes: 15)
        return c
    }()

    /// The same config with an analog clock screen, a second hand, the glucose as its own dial, and the date in one line.
    public static let configClockAnalog: WatchConfig = {
        var c = config
        c.clock = ClockScreen(
            places: [.top: .init(.date, .line)], settingsStaleMinutes: 15,
            analog: .init(hands: .dauphine, dial: .numbers, secondHand: true, glucoseDial: true))
        return c
    }()

    /// The same config with a bolus shown at one of the clock screen's places, and the watch going there once one is
    /// sent.
    public static let configClockBolus: WatchConfig = {
        var c = config
        c.afterSend = .clock
        c.clock = ClockScreen(places: ClockScreen.usualPlaces, settingsStaleMinutes: 15, bolus: .left)
        return c
    }()

    /// The same config in Tia mode, rounding even carb amounts up: odd carbs only.
    public static let configOddCarbs: WatchConfig = {
        var c = config
        c.oddCarbs = .up
        return c
    }()

    public static let status = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connected,
        glucose: Timed(GlucoseReading(mgdl: 142, trend: .rising, backup: false), at: now - 80),
        insulinOnBoardMilliunits: Timed(1250, at: now - 20), reservoirMilliunits: Timed(143_500, at: now - 40),
        battery: Timed(BatteryReading(percent: 72, charging: false), at: now - 40),
        basal: Timed(.active(milliunitsPerHour: 850), at: now - 40), lastBolusMilliunits: Timed(3200, at: now - 5400),
        calculator: Timed(
            CalculatorSettings(
                carbRatioMilligramsPerUnit: 7500, correctionFactor: 40, targetMgdl: 110, maxBolusMilliunits: 25_000),
            at: now - 20), controlIQ: Timed(ControlIQReading(enabled: true, activity: .normal), at: now - 40),
        maxBasalMilliunitsPerHour: Timed(3000, at: now - 600), lastAutoCorrectionAt: now - 2700, bolusBlock: nil,
        alerts: [
            AlertItem(
                id: "pump.alert.2", title: "Low insulin", body: "50 units or less remain.", severity: .warning,
                intent: .alert, dismissable: true),
            AlertItem(
                id: "app.pumpDisconnected", title: "Pump disconnected",
                body: "faBolus hasn't reached the pump for 15 minutes.", severity: .warning, intent: .alert,
                dismissable: false)
        ], remoteLimitMilliunits: 10_000)

    /// A status with the missed-meal alert, its Bolus and Dismiss offered and the estimate as a pre-fill (the
    /// user turned pre-fill on).
    public static let statusMissedMeal = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connected,
        glucose: Timed(GlucoseReading(mgdl: 212, trend: .up, backup: false), at: now - 60), bolusBlock: nil,
        alerts: [
            AlertItem(
                id: "advice.missedMeal", title: "Possible missed meal",
                body: "Your glucose is rising as if you ate without a bolus.", severity: .info, intent: .alert,
                dismissable: false, actions: [.bolus, .dismiss], prefillCarbs: 35)
        ])

    /// A status from a pump with no screen of its own: a malfunction repeating until acknowledged, which the
    /// remote can't clear on the pump and offers to acknowledge, and a repeating alarm it may clear on the pump.
    public static let statusAcknowledge = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connected, bolusBlock: .pumpCannotBolus,
        alerts: [
            AlertItem(
                id: "pumpalert-malfunction-9", title: "Pump malfunction",
                body: "Pump stopped. Call Tandem: 1-877-801-6901", severity: .critical,
                intent: .alert, dismissable: false, actions: [.acknowledge]),
            AlertItem(
                id: "pumpalert-2-3", title: "Occlusion", body: "Insulin flow is blocked.", severity: .critical,
                intent: .alert, dismissable: true, actions: [.acknowledge])
        ])

    /// A status from a pump with no screen of its own: its CGM reading never corrects a dose, it takes an
    /// extended bolus from the remote (2 hours at most with Control-IQ on), and an extended bolus's later part
    /// runs.
    public static let statusMobiExtended = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connected,
        glucose: Timed(GlucoseReading(mgdl: 142, trend: nil, backup: false, caution: .notReported), at: now - 80),
        insulinOnBoardMilliunits: Timed(3100, at: now - 20), bolusBlock: .bolusInProgress,
        activeBolus: ActiveBolus(
            requestedMilliunits: 4000, deliveredMilliunits: nil, startedAt: now - 1800,
            extended: ExtendedPart(laterMilliunits: 2000, durationSeconds: 7200)),
        extendedOffer: ExtendedBolusOffer(longestSeconds: 7200, stepMilliunits: 50), noPumpScreen: true)

    /// A bolus all now running beside an extended bolus's later part, which blocks another until it ends: what the
    /// phone sends when a pump that allows it boluses during a later part.
    public static let statusLaterPartBeside = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connected, bolusBlock: .bolusInProgress,
        activeBolus: ActiveBolus(requestedMilliunits: 1000, deliveredMilliunits: 250, startedAt: now - 20),
        noPumpScreen: true,
        laterPart: LaterPart(laterMilliunits: 2000, durationSeconds: 7200, startedAt: now - 1800))

    /// A pump with no screen whose last bolus's outcome is unknown: the remote may review and clear it.
    public static let statusOutcomeUnknownReviewable = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connected, bolusBlock: .outcomeUnknown,
        unknownReviewable: true, noPumpScreen: true)

    /// A pump that takes a bolus from the phone only.
    public static let statusRemoteBolusNotOffered = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connected, bolusBlock: .remoteBolusNotOffered)

    /// A status before anything has been read, with bolusing blocked.
    public static let statusMinimal = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connecting, bolusBlock: .pumpNotConnected)

    /// A status while a bolus is running, glucose from the backup source and stale, basal suspended.
    public static let statusDelivering = StatusPayload(
        sentAt: now, configRevision: config.revision, pumpLink: .connected,
        glucose: Timed(GlucoseReading(mgdl: 38, trend: nil, backup: true), at: now - 900),
        insulinOnBoardMilliunits: Timed(4050, at: now - 10), basal: Timed(.suspended, at: now - 10),
        bolusBlock: .bolusInProgress,
        activeBolus: ActiveBolus(requestedMilliunits: 4000, deliveredMilliunits: 1250, startedAt: now - 30))

    /// The full status, its CGM reading one the pump says not to correct from: the remote doses carbs only.
    public static let statusGlucoseCaution: StatusPayload = {
        var s = status
        s.glucose = Timed(GlucoseReading(mgdl: 142, trend: .rising, backup: false, caution: .checkBG), at: now - 80)
        return s
    }()

    /// A pump-set temp rate of 150 %, with the CGM session's start and last calibration.
    public static let statusTempRate: StatusPayload = {
        var s = status
        s.basal = Timed(.tempRate(milliunitsPerHour: 1200, percent: 150), at: now - 40)
        s.cgmSession = Timed(
            CGMSessionTimes(startedAt: now - 3 * 86400, lastCalibrationAt: now - 5 * 3600), at: now - 40)
        return s
    }()

    /// A low cartridge of a known size, the pump charging, and a CGM session whose end the pump reports.
    public static let statusLevels: StatusPayload = {
        var s = status
        s.reservoirMilliunits = Timed(14_000, at: now - 40)
        s.reservoirFullMilliunits = 200_000
        s.reservoirLow = true
        s.battery = Timed(BatteryReading(percent: 41, charging: true), at: now - 40)
        s.cgmSession = Timed(
            CGMSessionTimes(startedAt: now - 3 * 86400, lastCalibrationAt: nil, endsAt: now + 7 * 86400), at: now - 40)
        return s
    }()

    /// Basal-IQ has stopped basal for a predicted low; the temp rate's percent not read yet elsewhere, and a
    /// session with no calibration.
    public static let statusBasalIQ: StatusPayload = {
        var s = status
        s.basal = Timed(.basalIQSuspended, at: now - 40)
        s.cgmSession = Timed(CGMSessionTimes(startedAt: now - 86400, lastCalibrationAt: nil), at: now - 40)
        return s
    }()

    /// Carbs off on the pump: the calculator's food entry is units, and the carb ratio is sent as 0.
    public static let statusCarbsOff: StatusPayload = {
        var s = status
        s.calculator = s.calculator.map { c in
            var v = c.value
            v.carbRatioMilligramsPerUnit = 0
            v.carbsOff = true
            return Timed(v, at: c.at)
        }
        return s
    }()

    public static let history = HistoryPayload(
        sentAt: now,
        points: (0..<6).map {
            HistoryPayload.Point(at: now - 1500 + $0 * 300, mgdl: [118, 121, 127, 133, 138, 142][$0])
        })

    /// The answer to `poll-history-after`: the last two of `history`'s points.
    public static let historyAfter = HistoryPayload(
        sentAt: now, points: Array(history.points.suffix(2)), after: now - 600)

    public static let fixtures: [Fixture] = [
        v2("status", .status(status)),
        v2("status-minimal", .status(statusMinimal)),
        v2("status-missed-meal", .status(statusMissedMeal)),
        v2("status-acknowledge", .status(statusAcknowledge)),
        v2("status-delivering", .status(statusDelivering)),
        v2("status-mobi-extended", .status(statusMobiExtended)),
        v2("status-later-part-beside", .status(statusLaterPartBeside)),
        v2("status-outcome-unknown-reviewable", .status(statusOutcomeUnknownReviewable)),
        v2("status-remote-bolus-not-offered", .status(statusRemoteBolusNotOffered)),
        v2("status-glucose-caution", .status(statusGlucoseCaution)),
        v2("status-carbs-off", .status(statusCarbsOff)),
        v2("status-temp-rate", .status(statusTempRate)),
        v2("status-basal-iq", .status(statusBasalIQ)),
        v2("status-levels", .status(statusLevels)),
        v2("config", .config(config)),
        v2("config-clock", .config(configClock)),
        v2("config-clock-analog", .config(configClockAnalog)),
        v2("config-clock-bolus", .config(configClockBolus)),
        v2("config-line", .config(configLine)),
        v2("config-detail-rows", .config(configDetailRows)),
        v2("config-auto-correction", .config(configAutoCorrection)),
        v2("config-mute-one-way", .config(configMuteOneWay)),
        v2("config-check-wearer", .config(configCheckWearer)),
        v2("config-odd-carbs", .config(configOddCarbs)),
        v2("history", .history(history)),
        v2("history-after", .history(historyAfter)),
        v2(
            "bolusOutcome-delivering",
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: "1793534390-7-118220", outcome: .delivering, requestedMilliunits: 4000,
                    deliveredMilliunits: nil, message: nil, sentAt: now))),
        v2(
            "bolusOutcome-delivered",
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: "1793534390-7-118220", outcome: .delivered, requestedMilliunits: 4000,
                    deliveredMilliunits: 4000, message: nil, sentAt: now))),
        v2(
            "bolusOutcome-failed",
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: "1793534390-8-120004", outcome: .failed, requestedMilliunits: nil,
                    deliveredMilliunits: nil, message: "Remote control is turned off — remotes are read-only.",
                    sentAt: now))),
        // Not delivered until the user confirms on the watch, which sends the dose again as a new request.
        v2(
            "bolusOutcome-confirm",
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: "1793534390-12-121500", outcome: .failed, requestedMilliunits: nil,
                    deliveredMilliunits: nil,
                    message: "Too many boluses: the pump may not track IOB. Low insulin: 4.00 U left.",
                    confirm: [.tooManyBoluses, .lowInsulin], sentAt: now))),
        // The pump's count couldn't be read for this dose: the limits go unchecked, a confirmation of its own.
        v2(
            "bolusOutcome-confirm-limits-not-checked",
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: "1793534390-15-121700", outcome: .failed, requestedMilliunits: nil,
                    deliveredMilliunits: nil,
                    message: "Bolus limits not checked: the pump's hourly count couldn't be read.",
                    confirm: [.bolusLimitsNotChecked], sentAt: now))),
        v2(
            "dismissResult",
            .dismissResult(
                DismissResultPayload(requestId: "1793534395-r3-119001", alertId: "pump.alert.2", result: .cleared))),
        v2("incompatible", .incompatible(IncompatiblePayload(peerVersion: 3))),
        // The review of an unknown outcome on a pump with no screen, and why there may be none.
        v2(
            "unknownReview",
            .unknownReview(
                UnknownReviewPayload(
                    requestId: "1793534395-u1-119400",
                    answer: .review(
                        .init(
                            readAt: now - 5,
                            outcomes: [.init(requestedMilliunits: 4000, at: now - 600)],
                            lastBolus: .init(requestedMilliunits: 4000, deliveredMilliunits: 4000, at: now - 640),
                            insulinOnBoardMilliunits: 3600)), sentAt: now))),
        v2(
            "unknownReview-no-bolus",
            .unknownReview(
                UnknownReviewPayload(
                    requestId: "1793534395-u2-119410",
                    answer: .review(
                        .init(
                            readAt: now - 5, outcomes: [.init(requestedMilliunits: 2500, at: now - 300)],
                            lastBolus: nil, insulinOnBoardMilliunits: 0)), sentAt: now))),
        // An extended bolus's outcome unknown: the pump's last extended part beside its last bolus.
        v2(
            "unknownReview-extended",
            .unknownReview(
                UnknownReviewPayload(
                    requestId: "1793534395-u4-119430",
                    answer: .review(
                        .init(
                            readAt: now - 5, outcomes: [.init(requestedMilliunits: 6000, at: now - 900)],
                            lastBolus: .init(requestedMilliunits: 3000, deliveredMilliunits: 3000, at: now - 7400),
                            lastExtended: .init(requestedMilliunits: 3000, deliveredMilliunits: 3000, at: now - 200),
                            insulinOnBoardMilliunits: 4100)), sentAt: now))),
        v2(
            "unknownReview-still-running",
            .unknownReview(
                UnknownReviewPayload(requestId: "1793534395-u5-119440", answer: .none(.bolusRunning), sentAt: now))),
        v2(
            "unknownReview-not-read",
            .unknownReview(
                UnknownReviewPayload(requestId: "1793534395-u3-119420", answer: .none(.pumpNotRead), sentAt: now))),
        v2(
            "clearUnknownResult",
            .clearUnknownResult(
                ClearUnknownResultPayload(requestId: "1793534395-c1-119500", result: .cleared, sentAt: now))),
        v2(
            "clearUnknownResult-stale",
            .clearUnknownResult(
                ClearUnknownResultPayload(requestId: "1793534395-c2-119510", result: .stale, sentAt: now))),
        // A remote's poll carries its app version, which a release keeps equal to the phone's
        // MARKETING_VERSION; the watch writes its poll from that constant, so its tests compare this one.
        v2(
            "poll",
            .poll(
                PollPayload(
                    configRevision: config.revision, awaitingRequestId: "1793534390-7-118220", wantsHistory: true,
                    freshGlucose: false, appVersion: "0.4.0"))),
        // A watch that holds the chart up to a time and missed what came after.
        v2(
            "poll-history-after",
            .poll(
                PollPayload(
                    configRevision: config.revision, awaitingRequestId: nil, wantsHistory: true, freshGlucose: false,
                    appVersion: "0.4.0", historyAfter: now - 600))),
        // The user opened the watch app or pressed something since the last poll.
        v2(
            "poll-user-acted",
            .poll(
                PollPayload(
                    configRevision: config.revision, awaitingRequestId: nil, wantsHistory: false, freshGlucose: false,
                    appVersion: "0.4.0", userActed: true))),
        // A watch app that handles a pump with no screen of its own.
        v2(
            "poll-no-screen-pump",
            .poll(
                PollPayload(
                    configRevision: config.revision, awaitingRequestId: nil, wantsHistory: false, freshGlucose: false,
                    appVersion: "0.4.0", noScreenPump: true))),
        v2(
            "poll-empty",
            .poll(
                PollPayload(
                    configRevision: nil, awaitingRequestId: nil, wantsHistory: false, freshGlucose: true,
                    appVersion: "0.4.0"))),
        v2(
            "bolus-units",
            .bolus(
                BolusRequestPayload(
                    requestId: "1793534390-7-118220", sentAt: now - 10, amount: .units(milliunits: 4000),
                    glucoseMgdl: nil, includeStaleGlucose: false))),
        v2(
            "bolus-carbs",
            .bolus(
                BolusRequestPayload(
                    requestId: "1793534390-9-118999", sentAt: now - 10,
                    amount: .calculator(carbsGrams: 45, estimateMilliunits: 6000), glucoseMgdl: 142,
                    includeStaleGlucose: false))),
        v2(
            "bolus-carbs-stale",
            .bolus(
                BolusRequestPayload(
                    requestId: "1793534390-10-119500", sentAt: now - 10,
                    amount: .calculator(carbsGrams: 30, estimateMilliunits: 4000), glucoseMgdl: 160,
                    includeStaleGlucose: true))),
        // The same dose sent again once the user confirmed what the phone asked.
        v2(
            "bolus-carbs-confirmed",
            .bolus(
                BolusRequestPayload(
                    requestId: "1793534390-13-121520", sentAt: now - 10,
                    amount: .calculator(carbsGrams: 45, estimateMilliunits: 6000), glucoseMgdl: 142,
                    includeStaleGlucose: false, confirmed: [.tooManyBoluses, .lowInsulin]))),
        v2(
            "bolus-units-limits-not-checked-confirmed",
            .bolus(
                BolusRequestPayload(
                    requestId: "1793534390-16-121720", sentAt: now - 10, amount: .units(milliunits: 2000),
                    glucoseMgdl: nil, includeStaleGlucose: false, confirmed: [.bolusLimitsNotChecked]))),
        // Carbs only: the user declined to correct from the reading named, so the estimate has no correction.
        v2(
            "bolus-carbs-no-correction",
            .bolus(
                BolusRequestPayload(
                    requestId: "1793534390-14-121600", sentAt: now - 10,
                    amount: .calculator(carbsGrams: 45, estimateMilliunits: 6000), glucoseMgdl: 142,
                    includeStaleGlucose: false, declineCorrection: true))),
        // Carbs off on the pump: 3 U for the food, through the calculator, with no carbs.
        v2(
            "bolus-insulin-food",
            .bolus(
                BolusRequestPayload(
                    requestId: "1793534390-15-121700", sentAt: now - 10,
                    amount: .insulinCalculator(foodMilliunits: 3000, estimateMilliunits: 3800), glucoseMgdl: 142,
                    includeStaleGlucose: false))),
        // An extended bolus: 45 g, half the food's insulin now with the whole correction, the rest over 2 hours.
        v2(
            "bolus-carbs-extended",
            .bolus(
                BolusRequestPayload(
                    requestId: "1793534390-17-121800", sentAt: now - 10,
                    amount: .calculator(carbsGrams: 45, estimateMilliunits: 6000), glucoseMgdl: nil,
                    includeStaleGlucose: false,
                    extended: ExtendedRequest(
                        nowPercent: 50, durationSeconds: 7200, nowMilliunits: 3000, laterMilliunits: 3000),
                    noScreenPump: true))),
        v2("reviewUnknown", .reviewUnknown(ReviewUnknownPayload(requestId: "1793534395-u1-119400"))),
        v2(
            "clearUnknown",
            .clearUnknown(ClearUnknownPayload(requestId: "1793534395-c1-119500", reviewId: "1793534395-u1-119400"))),
        v2("cancel", .cancel(CancelPayload(requestId: "1793534399-11-121000", bolusRequestId: "1793534390-7-118220"))),
        v2("dismiss", .dismiss(DismissPayload(requestId: "1793534395-r3-119001", alertId: "pump.alert.2"))),
        // The missed-meal alert's actions, answered on the watch. Neither doses.
        v2(
            "alertAction-bolus",
            .alertAction(
                AlertActionPayload(requestId: "1793534395-r5-119100", alertId: "advice.missedMeal", action: .bolus))),
        v2(
            "alertAction-dismiss",
            .alertAction(
                AlertActionPayload(requestId: "1793534395-r6-119200", alertId: "advice.missedMeal", action: .dismiss))),
        v2(
            "alertAction-acknowledge",
            .alertAction(
                AlertActionPayload(
                    requestId: "1793534395-r7-119300", alertId: "pumpalert-malfunction-9", action: .acknowledge))),
        // What the old apps send, so each side can test meeting one.
        Fixture(
            name: "v1-statusRead-from-watch",
            wire: .object([
                "version": .int(1), "kind": .string("statusRead"), "requestId": .string("1793534390-r4-118000")
            ])),
        Fixture(
            name: "v1-bolusRequest-from-watch",
            wire: .object([
                "version": .int(1), "kind": .string("bolusRequest"), "requestId": .string("1793534390-7-118220"),
                "units": .double(2.5), "sentAt": .int(now - 5)
            ])),
        Fixture(
            name: "v1-statusRead-from-phone",
            wire: .object([
                "version": .int(1), "kind": .string("statusRead"), "requestId": .string("1793534390-r4-118000"),
                "units": .double(1.25), "bgMgdl": .double(142), "message": .string("Connected"),
                "trend": .string("up45"), "glucoseEpochSec": .int(now - 80), "canBolus": .bool(true),
                "garminBolusEnabled": .bool(true)
            ])),
        Fixture(
            name: "v1-bolusStatus-from-phone",
            wire: .object([
                "version": .int(1), "kind": .string("bolusStatus"), "requestId": .string("1793534390-7-118220"),
                "status": .string("delivered"), "deliveredUnits": .double(4.0)
            ])),
        Fixture(
            name: "v1-reply-to-statusRead",
            wire: LegacyV1.reply(to: .init(kind: "statusRead", requestId: "1793534390-r4-118000")) ?? .null),
        Fixture(
            name: "v1-reply-to-bolusRequest",
            wire: LegacyV1.reply(to: .init(kind: "bolusRequest", requestId: "1793534390-7-118220")) ?? .null)
    ]

    private static func v2(_ name: String, _ message: RemoteMessage) -> Fixture {
        Fixture(name: name, wire: message.wire, message: message)
    }
}
