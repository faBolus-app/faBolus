import Alerts
import NightscoutUpload
import PhoneApp
import PumpScript
import SnapshotTesting
import SwiftUI
import Testing
import faBolusCore

@testable import faBolus

/// Every screen, light and dark, recorded on iPhone 17 at iOS 27.2 (scripts/test-ios.sh). A failure here is a
/// screen that changed: re-record deliberately (`SNAPSHOT_TESTING_RECORD=all`) and look at the new images. On an
/// earlier iOS the screens are drawn and not compared (`checkSnapshot`).
@MainActor
@Suite(.serialized) struct ScreenSnapshotTests {
    static let precision: Float = 0.99
    static let perceptual: Float = 0.98

    func check<V: View>(
        _ name: String, _ view: V, height: CGFloat? = nil, fileID: StaticString = #fileID,
        file: StaticString = #filePath, testName: String = #function, line: UInt = #line, column: UInt = #column
    ) {
        for dark in [false, true] {
            var config = ViewImageConfig.iPhone13Pro(.portrait)
            if let height { config.size = CGSize(width: config.size!.width, height: height) }
            checkSnapshot(
                of: view.hosted(dark: dark),
                as: .image(on: config, precision: Self.precision, perceptualPrecision: Self.perceptual),
                named: "\(name)-\(dark ? "dark" : "light")", fileID: fileID, file: file, testName: testName, line: line,
                column: column)
        }
    }

    /// The dashboard chart with a 40–250 plot, highs above 250 and lows below 40: a reading off the plot is
    /// drawn on its edge as a hollow ring, unlike the filled dot of a reading at the edge.
    @Test func chartOffThePlot() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let mgdl = (0..<36).map { i in i < 12 ? 320 - i * 20 : i < 22 ? 90 - (i - 12) * 6 : 36 + (i - 22) * 10 }
        let readings = mgdl.enumerated().map { i, v in
            GlucoseReading(date: now.addingTimeInterval(Double(i - 35) * 300), mgdl: v)
        }
        let chart = GlucoseChartView(
            readings: readings, windowHours: 3, showIOB: false, showBolusBars: false, floor: 40, ceiling: 250, now: now
        )
        .padding()
        check("offThePlot", chart, height: 220)
        // As a line: the segments that reach a reading off the plot are dotted along its edge, and a 30-minute
        // gap in the readings isn't joined.
        let gapped = readings.filter { !(16...20).contains(Int($0.date.timeIntervalSince(now) / 300) + 35) }
        let line = GlucoseChartView(
            readings: gapped, windowHours: 3, showIOB: false, showBolusBars: false, floor: 40, ceiling: 250,
            style: .line, now: now
        )
        .padding()
        check("offThePlot-line", line, height: 220)
    }

    @Test func dashboard() async {
        // Basal at 1.1 U/h from before the window, 0.8 U/h (the pump's current rate) from 100 minutes ago,
        // and a 25-minute suspension.
        let model = await SnapshotFixture.model { mock in
            let pump = mock.pump, at = pump.wallClockAtStart
            func rate(_ u: Float) -> [UInt8] {
                (0..<4).map { UInt8((u.bitPattern >> (8 * UInt32($0))) & 0xFF) } + [UInt8](repeating: 0, count: 12)
            }
            _ = pump.appendHistory(typeId: 3, at: at - 4 * 3600, body: rate(1.1))
            _ = pump.appendHistory(typeId: 3, at: at - 6000, body: rate(0.8))
            _ = pump.appendHistory(typeId: 11, at: at - 4200, body: [])
            _ = pump.appendHistory(typeId: 12, at: at - 2700, body: [])
            // Two delivered boluses, so the bars are drawn against the basal lane.
            for (id, ago, units) in [(41, 8400, Float(3)), (42, 1800, 1.5)] {
                _ = pump.appendHistory(
                    typeId: 20, at: at - UInt32(ago),
                    body: ScriptedPump.bolusCompletedBody(
                        bolusId: id, completionStatus: 3, iob: units, delivered: units, requested: units))
            }
        }
        check("connected", HomeView(model: model), height: 1700)
    }

    /// The chart with everything it draws at once: glucose, boluses, an IOB curve that decays after each,
    /// basal changes and a suspension, so the lanes and scales are seen together.
    @Test func chartWithEverything() {
        let now = SnapshotFixture.origin
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let readings = (0..<36).map { i in
            GlucoseReading(date: ago(Double(175 - i * 5)), mgdl: 120 + Int(55 * sin(Double(i) / 6)))
        }
        let boluses = [BolusMarker(date: ago(140), units: 3), BolusMarker(date: ago(30), units: 1.5)]
        // Each bolus's insulin on board falls off over about three hours.
        let iob = stride(from: 180.0, through: 0, by: -5).map { m in
            let left = boluses.reduce(0.0) { sum, b in
                let since = b.date.distance(to: ago(m)) / 3600
                return since < 0 ? sum : sum + b.units * max(0, 1 - since / 3)
            }
            return IOBSample(date: ago(m), iob: left)
        }
        let changes = [
            DeliveryChange(date: ago(240), kind: .basalRate, unitsPerHour: 1.1),
            DeliveryChange(date: ago(100), kind: .basalRate, unitsPerHour: 0.8),
            DeliveryChange(date: ago(70), kind: .suspended),
            DeliveryChange(date: ago(45), kind: .resumed)
        ]
        // A rate that starts low and peaks later: the lane's scale label is at the peak's height, not the
        // rate at the left edge.
        let rising = [
            DeliveryChange(date: ago(240), kind: .basalRate, unitsPerHour: 0.4),
            DeliveryChange(date: ago(90), kind: .basalRate, unitsPerHour: 1.5),
            DeliveryChange(date: ago(40), kind: .basalRate, unitsPerHour: 0.9)
        ]
        for (name, deliveryChanges, showBasal) in [
            ("everything", changes, true), ("basal-off", changes, false), ("rising", rising, true)
        ] {
            check(
                name,
                GlucoseChartView(
                    readings: readings, iob: iob, boluses: boluses, deliveryChanges: deliveryChanges,
                    showBasal: showBasal, now: now
                )
                .padding().frame(width: 390, height: 260), height: 260)
        }
    }

    /// The chart's press-and-drag readout, with the basal rate and with pumping suspended.
    @Test func chartReadout() {
        let t0 = SnapshotFixture.origin
        let chart = DeliveredBasal(
            changes: [
                DeliveryChange(date: t0, kind: .basalRate, unitsPerHour: 0.8),
                DeliveryChange(date: t0.addingTimeInterval(1800), kind: .suspended)
            ], from: t0, to: t0.addingTimeInterval(3600))
        let glucose = [GlucoseReading(date: t0.addingTimeInterval(600), mgdl: 128)]
        for (name, at) in [("rate", 600.0), ("suspended", 2400.0)] {
            let readout = ChartReadout(
                at: t0.addingTimeInterval(at), glucose: glucose,
                iob: [IOBSample(date: t0.addingTimeInterval(600), iob: 1.2)],
                boluses: [], basal: chart)
            check(name, ReadoutCard(readout: readout, unit: .mgdl).padding().frame(maxWidth: .infinity), height: 260)
        }
    }

    /// The basal pill for a temp rate with its percent, one whose percent isn't read yet, a zero temp rate,
    /// a suspended pump, and Basal-IQ's suspension.
    @Test func basalPill() {
        let now = SnapshotFixture.origin
        let states: [BasalDeliveryState] = [
            .tempRate(unitsPerHour: 1.2, percent: 150), .tempRate(unitsPerHour: 0.8, percent: nil),
            .tempRate(unitsPerHour: 0, percent: 0), .suspended, .basalIQSuspended
        ]
        let displays = states.map { basal in
            var pump = PumpState()
            pump.basalDeliveryState = Observed(basal, measuredAt: now, receivedAt: now)
            return PumpDisplay(
                pump: pump, freshness: .standard, unit: .mgdl, showUnitLabels: false, lastAutoCorrection: nil, now: now)
        }
        let pills = VStack(spacing: 10) {
            ForEach(displays.indices, id: \.self) { StatusPillsView(display: displays[$0], order: ["basal"]) }
        }
        check("states", pills.padding(), height: 400)
    }

    /// The pills with the pump's marks: the time left of insulin, an automatic bolus running and a
    /// calibration due.
    @Test func markedPills() {
        let now = SnapshotFixture.origin
        func at<V>(_ v: V) -> Observed<V> { Observed(v, measuredAt: now, receivedAt: now) }
        var pump = PumpState()
        pump.insulinOnBoard = at(1.5)
        pump.insulinActionTimeLeft = at(5400)
        pump.statusIcons = at(PumpStatusIcons(bolus: .autoBolus, transmitter: .inRange, calibrationDue: true))
        pump.cgmSessionActive = at(true)
        pump.cgmSessionRunning = at(true)
        pump.lastBolus = at(DoseEntry(startDate: now.addingTimeInterval(-600), programmedUnits: 2, deliveredUnits: 2))
        let display = PumpDisplay(
            pump: pump, freshness: .standard, unit: .mgdl, showUnitLabels: false, lastAutoCorrection: nil, now: now)
        check("marks", StatusPillsView(display: display, order: ["iob", "lastBolus", "cgm"]).padding(), height: 200)
    }

    /// A bolus delivering and a cancel the pump hasn't answered after 5 s: the line says to use the pump to
    /// stop it now.
    @Test func dashboardCancelling() async {
        let model = await SnapshotFixture.model { $0.pump.startBolus(id: 12, milliunits: 5000) }
        check("cancelling", HomeView(model: model, cancelMessage: PumpMessages.cancelSlow), height: 1700)
    }

    /// The reading with all it can have beside it: a fast arrow, its unit and the backup source. The number and the arrow
    /// stay whole, at the largest text too.
    @Test func glucoseCard() async {
        let model = await SnapshotFixture.model { mock in
            mock.pump.glucose = (312, 60)
            mock.pump.trendIcon = 1
        }
        model.settings.showGlucoseUnitLabels = true
        let display = model.pumpDisplay(now: model.now)
        let cards = VStack(spacing: 12) {
            StatusRingView(display: display)
            StatusRingView(display: display, failoverSource: "Dexcom Share", bolusInProgress: true)
        }
        check("card", NavigationStack { cards }, height: 500)
        check("card-largest", NavigationStack { cards }.environment(\.dynamicTypeSize, .accessibility5), height: 1100)
    }

    @Test func dashboardWithNoPump() async {
        let model = await SnapshotFixture.model(paired: false)
        check("unpaired", HomeView(model: model))
    }

    @Test func bolus() async {
        let model = await SnapshotFixture.model()
        check("empty", NavigationStack { BolusEntryView(model: model) })
        let flow = BolusFlow(model: model)
        flow.carbsText = "45"
        flow.entryChanged()
        check("carbs", NavigationStack { BolusEntryView(model: model, initialFlow: flow) })
        // A typed low: the suggestion is reduced and the screen says to eat carbs.
        let low = BolusFlow(model: model)
        low.carbsText = "45"
        low.glucoseText = "60"
        low.entryChanged()
        check("low", NavigationStack { BolusEntryView(model: model, initialFlow: low) })
        // A typed glucose above target: the screen asks whether to correct, a card for each whole dose.
        let asked = BolusFlow(model: model)
        asked.carbsText = "45"
        asked.glucoseText = "220"
        asked.entryChanged()
        check("correction", NavigationStack { BolusEntryView(model: model, initialFlow: asked) })
        asked.chooseCorrection(apply: true)
        check("corrected", NavigationStack { BolusEntryView(model: model, initialFlow: asked) })
        // The glucose moves after the choice: the cards change, the choice clears, the screen says which way.
        asked.glucoseText = "200"
        asked.entryChanged()
        check("correction-changed", NavigationStack { BolusEntryView(model: model, initialFlow: asked) })
        // A dose typed by hand: no card chosen, and the way back to them.
        asked.unitsTyped("5")
        check("own-dose", NavigationStack { BolusEntryView(model: model, initialFlow: asked) })
        // Below target from 70 up: whether to reduce.
        let reduce = BolusFlow(model: model)
        reduce.carbsText = "45"
        reduce.glucoseText = "90"
        reduce.entryChanged()
        check("reduce", NavigationStack { BolusEntryView(model: model, initialFlow: reduce) })
        // Auto-accept corrections on: both cards still show, the corrected one chosen for the user.
        let autoModel = await SnapshotFixture.model()
        autoModel.settings.autoAcceptCorrection = true
        let auto = BolusFlow(model: autoModel)
        auto.carbsText = "45"
        auto.glucoseText = "220"
        auto.entryChanged()
        check("auto-corrected", NavigationStack { BolusEntryView(model: autoModel, initialFlow: auto) })
        // Tia mode: an even entry is dosed as the odd amount below it, and the screen says so.
        let tiaModel = await SnapshotFixture.model()
        tiaModel.settings.tiaMode = true
        let tia = BolusFlow(model: tiaModel)
        tia.carbsText = "44"
        tia.entryChanged()
        check("tiaMode", NavigationStack { BolusEntryView(model: tiaModel, initialFlow: tia) })
        // A CGM reading too old to include: the screen says carbs only, and Confirm asks nothing.
        let staleModel = await SnapshotFixture.model { $0.pump.glucose = (180, 30 * 60) }
        let stale = BolusFlow(model: staleModel)
        stale.carbsText = "45"
        stale.entryChanged()
        check("carbs-only-stale", NavigationStack { BolusEntryView(model: staleModel, initialFlow: stale) })
        // A reading the pump flags (a Libre's Check BG icon): the screen says why, and Confirm asks nothing.
        let flaggedModel = await SnapshotFixture.model { $0.pump.trendIcon = 9 }
        let flagged = BolusFlow(model: flaggedModel)
        flagged.carbsText = "45"
        flagged.entryChanged()
        check("carbs-only-flagged", NavigationStack { BolusEntryView(model: flaggedModel, initialFlow: flagged) })
        // Carbs off on the pump: the food field takes insulin units, and the glucose still corrects.
        let carbsOffModel = await SnapshotFixture.model { $0.pump.carbEntryEnabled = false }
        let carbsOff = BolusFlow(model: carbsOffModel)
        carbsOff.carbsText = "3"
        carbsOff.carbsEdited()
        check("carbs-off", NavigationStack { BolusEntryView(model: carbsOffModel, initialFlow: carbsOff) })
        // And above target: the question's second card is "No correction", there being no carbs in it.
        let carbsOffHighModel = await SnapshotFixture.model {
            $0.pump.carbEntryEnabled = false
            $0.pump.glucose = (250, 60)
        }
        let carbsOffHigh = BolusFlow(model: carbsOffHighModel)
        carbsOffHigh.carbsText = "3"
        carbsOffHigh.carbsEdited()
        check(
            "carbs-off-question",
            NavigationStack { BolusEntryView(model: carbsOffHighModel, initialFlow: carbsOffHigh) })
    }

    /// The review of a calculator dose: carbs only, then corrected, as chosen on the screen.
    @Test func bolusReviewCalculator() async {
        let model = await SnapshotFixture.model()
        let flow = BolusFlow(model: model)
        flow.carbsText = "45"
        flow.glucoseText = "220"
        flow.entryChanged()
        guard let q = flow.correctionQuestion else {
            Issue.record("expected the correction question")
            return
        }
        let entry = PhoneDoseEntry(
            id: "snap",
            amount: .calculator(
                carbsGrams: 45, glucose: .typed(mgdl: 220), recommendedUnits: q.applyUnits, enteredUnits: q.applyUnits),
            answers: PhoneDoseAnswers(correction: .init(mgdl: 220, apply: false, units: q.declineUnits)))
        let dose = DoseComposer.composePhone(
            entry,
            context: DoseContext(
                pump: model.display, access: model.access, bolusBlock: nil, inputsRequestedAt: .distantPast,
                lastDeliveryAt: nil, remoteSizeLimitUnits: nil, freshness: model.freshness, now: model.now))
        guard case .deliver(let d) = dose else {
            Issue.record("expected a dose, got \(dose)")
            return
        }
        // At the sheet's height as the app shows it (half the screen).
        check(
            "review-carbs-only",
            BolusReviewSheet(dose: d, notices: BolusFlow.notices(d)) { _ in
            } onCancel: {
            }, height: 600)
        var corrected = entry
        corrected.answers.correction = .init(mgdl: 220, apply: true, units: q.applyUnits)
        guard
            case .deliver(let c) = DoseComposer.composePhone(
                corrected,
                context: DoseContext(
                    pump: model.display, access: model.access, bolusBlock: nil, inputsRequestedAt: .distantPast,
                    lastDeliveryAt: nil, remoteSizeLimitUnits: nil, freshness: model.freshness, now: model.now))
        else {
            Issue.record("expected the corrected dose")
            return
        }
        check(
            "review-corrected",
            BolusReviewSheet(dose: c, notices: BolusFlow.notices(c)) { _ in
            } onCancel: {
            }, height: 600)
    }

    @Test func bolusReview() async {
        let model = await SnapshotFixture.model()
        let flow = BolusFlow(model: model)
        flow.mode = .units
        flow.unitsTyped("1.5")
        let dose = DoseComposer.composePhone(
            PhoneDoseEntry(id: "snap", amount: .units(1.5)),
            context: DoseContext(
                pump: model.display, access: model.access, bolusBlock: nil, inputsRequestedAt: .distantPast,
                lastDeliveryAt: nil, remoteSizeLimitUnits: nil, freshness: model.freshness, now: model.now))
        if case .deliver(let d) = dose {
            check(
                "review",
                BolusReviewSheet(dose: d, notices: BolusFlow.notices(d)) { _ in
                } onCancel: {
                }, height: 600)
        }
    }

    /// A Mobi's review with the extended bolus chosen: the split above, the switch with its share and duration.
    @Test func bolusReviewExtended() async throws {
        let model = await SnapshotFixture.model(profile: .mobi())
        let context = DoseContext(
            pump: model.display, access: model.access, bolusBlock: nil, inputsRequestedAt: .distantPast,
            lastDeliveryAt: nil, remoteSizeLimitUnits: nil, freshness: model.freshness, now: model.now)
        guard
            case .deliver(let allNow) = DoseComposer.composePhone(
                PhoneDoseEntry(id: "snap", amount: .units(4)), context: context),
            case .deliver(let split) = DoseComposer.composePhone(
                PhoneDoseEntry(id: "snap", amount: .units(4), extended: .initial), context: context)
        else {
            Issue.record("expected both doses")
            return
        }
        let offer = try #require(DoseComposer.extendedOffer(for: allNow, context: context))
        check(
            "review-extended",
            BolusReviewSheet(
                dose: split, notices: BolusFlow.notices(split), extendedOffer: offer, extendedChoice: .initial
            ) { _ in
            } onCancel: {
            }, height: 640)
    }

    /// A Mobi delivering a bolus all now during an extended bolus's later part: each has its own cancel, named
    /// for the bolus it stops; and the review of a bolus then says it goes alongside.
    @Test func dashboardTwoBoluses() async throws {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
        }
        // The flow waits on the pump, whose clock moves only when run.
        func driving(_ work: @escaping @MainActor () async -> Void) async {
            var done = false
            Task { @MainActor in
                await work()
                done = true
            }
            for _ in 0..<120 where !done { await mock.run(model, for: 1) }
            #expect(done)
        }
        let flow = BolusFlow(model: model)
        flow.mode = .units
        flow.unitsTyped("4")
        await driving { await flow.confirm() }
        // Chosen, reviewed again, then sent.
        await driving { await flow.deliver(extended: .initial) }
        await driving { await flow.deliver(extended: .initial) }
        await mock.run(model, for: mock.pump.deliverySeconds(milliunits: 2000) + 60)

        let next = BolusFlow(model: model)
        next.mode = .units
        next.unitsTyped("2")
        await driving { await next.confirm() }
        let allNow = try #require(BolusEntryView.reviewedDose(next))
        check(
            "review-alongside-extended",
            BolusReviewSheet(
                dose: allNow, notices: BolusFlow.notices(allNow), extendedOffer: next.extendedOffer,
                alongsideExtended: next.alongsideExtended
            ) { _ in
            } onCancel: {
            }, height: 600)
        await driving { await next.deliver() }
        await mock.run(model, for: 20)
        #expect(model.cancellableBoluses.count == 2)
        check("two-boluses", HomeView(model: model), height: 1950)
    }

    /// A Mobi's unknown bolus beside the pump's last bolus and IOB, read just now.
    @Test func unknownOutcomeReview() async throws {
        var ledger = RemoteBolusLedger()
        let request = DoseRequest(id: "snap", origin: .phone, shape: .now(units: 2.5))
        _ = ledger.begin(request, now: SnapshotFixture.origin)
        ledger.markAccepted(request.ledgerKey, bolusId: 501, pumpKey: "mobi", now: SnapshotFixture.origin)
        ledger.markUnknown(request.ledgerKey, now: SnapshotFixture.origin.addingTimeInterval(20))
        let entry = try #require(ledger.entry(request.ledgerKey))
        let review = UnknownOutcomeReview(
            outcomes: [entry],
            pump: PumpRecordsReview(
                lastBolus: DoseEntry(
                    startDate: SnapshotFixture.origin.addingTimeInterval(-3 * 3600), programmedUnits: 4,
                    deliveredUnits: 4, syncIdentifier: "500"),
                insulinOnBoardUnits: 1.85, readAt: SnapshotFixture.origin.addingTimeInterval(60)))
        check(
            "unknown-outcome-review",
            UnknownOutcomeReviewSheet(review: review, wording: PumpWording(.mobi)) {
            } onCancel: {
            }, height: 640)
    }

    @Test func alerts() async {
        let model = await SnapshotFixture.model()
        check("pumpAlert", AlertsScreenView(model: model))
    }

    @Test func logbook() async {
        // A bolus that went in and one stopped from the phone (completed records, type 20).
        let model = await SnapshotFixture.model { mock in
            let pump = mock.pump
            _ = pump.appendHistory(
                typeId: 20, at: pump.wallClockAtStart - 2700,
                body: ScriptedPump.bolusCompletedBody(
                    bolusId: 41, completionStatus: 3, iob: 2, delivered: 2, requested: 2))
            _ = pump.appendHistory(
                typeId: 20, at: pump.wallClockAtStart - 1500,
                body: ScriptedPump.bolusCompletedBody(
                    bolusId: 42, completionStatus: 4, iob: 2.2, delivered: 0.4, requested: 1.5))
        }
        check("events", HistoryView(model: model))
    }

    @Test func settings() async {
        let model = await SnapshotFixture.model()
        check("root", SettingsView(model: model, navigation: AppNavigation()))
        check("pump", PumpTabView(model: model, navigation: AppNavigation()))
        check("pump-details", NavigationStack { PumpDetailsView(model: model) })
        check("bolus", NavigationStack { BolusSettingsView(model: model) })
        // Tia mode on: its rounding picker, and the footer naming which way an even amount goes.
        model.settings.tiaMode = true
        check("bolus-tiaMode", NavigationStack { BolusSettingsView(model: model) }, height: 1100)
        model.settings.tiaMode = false
        check("where-to-bolus", NavigationStack { WhereToBolusView(model: model) })
        check("cgm", NavigationStack { BackupCGMView(model: model) })
        check("freshness", NavigationStack { FreshnessSettingsView(settings: model.settings) })
        check("alerts", NavigationStack { AlertsSettingsView(model: model) }, height: 1100)
        check("alerts-low", NavigationStack { GlucoseAlertsView(model: model, topic: .low) }, height: 1100)
        check("alerts-high", NavigationStack { GlucoseAlertsView(model: model, topic: .high) }, height: 1100)
        check("alerts-pump-problems", NavigationStack { PumpProblemAlertsView(model: model) })
        check("alerts-bolus", NavigationStack { BolusResultAlertsView(model: model) })
        check("alerts-connection", NavigationStack { PumpConnectionAlertsView(model: model) })
        check("still-alerting", NavigationStack { StillAlertingView(model: model) }, height: 1100)
        check("quiet", NavigationStack { QuietModeSettingsView(model: model) }, height: 1300)
        check("bedtime", NavigationStack { BedtimeCheckSettingsView(model: model) }, height: 1700)
        // The missed-meal alert turned on: its pre-fill switch and what the check is doing.
        var missedMealOn = await model.alertPolicy()
        missedMealOn.setOn(true, for: .missedMeal)
        await model.setAlertPolicy(missedMealOn)
        check(
            "notifications-missedMeal",
            NavigationStack { MissedMealSettingsView(model: model, policy: missedMealOn) },
            height: 1100)
        check("display", NavigationStack { DisplaySettingsView(settings: model.settings) })
        check("devices", NavigationStack { ConnectedDevicesView(model: model) })
        check("focus", NavigationStack { FocusShortcutsView(model: model) })
        check("watch", NavigationStack { GarminSettingsView(model: model) })
        check("mac", NavigationStack { MacSettingsView(model: model) })
        check(
            "mac-pairing",
            MacPairingSteps(
                progress: .compare(code: "042917", peerName: "Studio"), problem: nil, accept: {}, again: {}),
            height: 500)
        check(
            "watch-chart",
            NavigationStack {
                WatchChartView(
                    settings: model.settings, hours: .constant(model.settings.watchChartRanges),
                    floor: .constant(nil), ceiling: .constant(nil))
            })
        // A build with the watch app: its page, its row and its switch.
        let watch = AppleWatchSetup(stage: .notInstalled)
        check(
            "apple-watch",
            NavigationStack { AppleWatchSettingsView(model: model) }.environment(\.appleWatchSetup, watch))
        check(
            "devices-apple-watch",
            NavigationStack { ConnectedDevicesView(model: model) }.environment(\.appleWatchSetup, watch))
        check(
            "where-to-bolus-apple-watch",
            NavigationStack { WhereToBolusView(model: model) }.environment(\.appleWatchSetup, watch))
        model.settings.watchClock.places = WatchClockChoices.suggested
        check("watch-clock", NavigationStack { WatchClockSettingsView(settings: model.settings) }, height: 1300)
        check("watch-clock-place", NavigationStack { WatchClockPlaceView(settings: model.settings, place: .left) })
        model.settings.watchClock.analog = true
        model.settings.watchClock.secondHand = true
        model.settings.watchClock.glucoseDial = true
        check("watch-clock-analog", NavigationStack { WatchClockSettingsView(settings: model.settings) }, height: 1500)
        // A bolus shown in a corner.
        model.settings.watchClock.analog = false
        model.settings.watchClock.bolusPlace = "bottomLeft"
        check("watch-clock-bolus", NavigationStack { WatchClockSettingsView(settings: model.settings) }, height: 1300)
        check("watch-face-values", NavigationStack { WatchFaceValuesView(settings: model.settings) })
        // A fixed version and build: the real ones change with every build. The licence list opens from here.
        check("help", NavigationStack { HelpDataView(model: model, version: "1.2.3 (45)", build: "0123456789+") })
        check("delete-data", NavigationStack { DeleteDataView(model: model) })
        check("hue", NavigationStack { HueLightsSettingsView(hue: model.hueLights) })
        check("nightscout", NavigationStack { NightscoutSettingsView(model: model) })
    }

    /// A site connected and boluses, basal and glucose on: the mock sends nothing, so none has gone yet. Then one that
    /// refused its token.
    @Test func nightscoutConnected() async throws {
        let secrets = MemorySecretStore()
        let site = try NightscoutSite("https://my-site.example")
        let token = try #require(NightscoutToken("fabolus-0123456789abcdef"))
        let found = SiteCheck(version: "15.0.9", openToAnyone: true)
        func model(refused: Bool) async -> AppModel {
            await SnapshotFixture.modelAndPump(adjust: {
                let store = NightscoutStore(defaults: $0.settingsDefaults, secrets: secrets)
                var connection = NightscoutConnection(site: site, check: found, connectedAt: SnapshotFixture.origin)
                connection.refused = refused
                _ = try? store.connect(connection, token: token)
                var choices = UploadChoices()
                for choice in [UploadChoices.Choice.bolusesAndCarbs, .basal, .glucose] {
                    choices.turnOn(choice, from: SnapshotFixture.origin)
                }
                store.save(choices)
                $0.nightscoutSecrets = secrets
            }).model
        }
        let connected = await model(refused: false)
        #expect(connected.nightscout.connection != nil)
        check("connected", NavigationStack { NightscoutSettingsView(model: connected) }, height: 1100)
        check("fill", NavigationStack { NightscoutFillView(model: connected) })
        func item(_ kind: UploadItem.Kind, _ number: Int) -> UploadItem {
            let type: NightscoutTreatment.EventType = kind == .bolus ? .bolus : .tempBasal
            return UploadItem(
                name: "\(kind)-\(number)", kind: kind, date: SnapshotFixture.origin,
                body: .treatment(
                    NightscoutTreatment(identifier: "\(number)", eventType: type, createdAt: SnapshotFixture.origin)))
        }
        func hours(_ hours: Double) -> Date { SnapshotFixture.origin.addingTimeInterval(hours * 3600) }
        let plan = FillPlan(
            items: (0..<4).map { item(.bolus, $0) } + (0..<61).map { item(.basal, $0) },
            leftOut: [
                .init(
                    from: hours(-168), to: hours(-30), reason: .otherSource,
                    missing: [.init(date: hours(-30.1), units: 1.25, grams: nil)]),
                .init(from: hours(-20), to: hours(-2), reason: .doesNotMatch, missing: [])
            ])
        check("fill-ready", NavigationStack { NightscoutFillView(model: connected, shown: .ready(plan)) }, height: 1000)
        let refused = await model(refused: true)
        check("refused", NavigationStack { NightscoutSettingsView(model: refused) }, height: 1200)
    }

    /// The alarm settings for a pump without its own screen, under a test's own ceiling: no pump raises it yet.
    /// The fixture's notifications allow no alarm channel, so the permissions screen warns.
    @Test func alarmSettings() async {
        let model = await SnapshotFixture.model()
        check(
            "notifications-alarms", NavigationStack { AlertRepeatSettingsView(model: model, ceiling: .critical) },
            height: 1900)
        var allOff = AlertPolicy()
        allOff.allAlertsOff = true
        check(
            "alerts-low-allOff",
            NavigationStack { GlucoseAlertsView(model: model, topic: .low, policy: allOff) }, height: 1100)
        // All alerts off for a pump without a screen: the bolus result still repeats, so its repeat and the
        // interval stay live, with a 2-minute interval chosen.
        var allOffTwoMinutes = allOff
        allOffTwoMinutes.repeatInterval = .twoMinutes
        check(
            "notifications-alarms-allOff",
            NavigationStack { AlertRepeatSettingsView(model: model, policy: allOffTwoMinutes, ceiling: .critical) },
            height: 1900)
        // Don't repeat: the footer says what the user gives up.
        var once = AlertPolicy()
        once.repeatInterval = .never
        check(
            "notifications-alarms-dontRepeat",
            NavigationStack { AlertRepeatSettingsView(model: model, policy: once, ceiling: .critical) },
            height: 1900)
        let noEntitlement = NotificationPermission(
            authorization: .authorized, alerts: .enabled, timeSensitive: .enabled, criticalAlerts: .notSupported,
            alarms: .notDetermined, inAppSound: true)
        check(
            "permissions",
            NavigationStack { AlertPermissionsView(model: model, permission: noEntitlement, ceiling: .critical) },
            height: 1100)
        let tslim = NotificationPermission(
            authorization: .authorized, alerts: .enabled, timeSensitive: .disabled, criticalAlerts: .notSupported,
            alarms: .unavailable, inAppSound: true)
        check(
            "permissions-tslim", NavigationStack { AlertPermissionsView(model: model, permission: tslim) },
            height: 1100)
        check(
            "own-alert",
            OwnAlertCard(title: "Urgent low", text: "52 mg/dL on the backup CGM.", repeats: true) {}.padding(),
            height: 260)
    }

    @Test func liveActivitySettings() async {
        let model = await SnapshotFixture.model()
        model.settings.liveActivityEnabled = true
        check("liveActivity", NavigationStack { LiveActivitySettingsView(settings: model.settings) }, height: 1300)
        check("liveActivity-chartLines", NavigationStack { LiveActivityChartLinesView(settings: model.settings) })
    }

    @Test func onboardingAndPairing() async {
        let model = await SnapshotFixture.model(paired: false)
        check("onboarding", ConnectPumpOnboardingView(model: model))
        check("disclosure", NotificationDisclosureView {})
        check("disclosure-mobi", NotificationDisclosureView(pumpHasNoScreen: true) {})
        check("pump-none", PumpTabView(model: model, navigation: AppNavigation()))
    }

    // MARK: - A Mobi

    /// The scripted Mobi's clock 3 minutes behind the phone's local time (the fixture's Los Angeles, in winter),
    /// in its seconds since 2008. faBolus sets it to the phone's as the link settles, so the card shows it in step.
    static let mobiClock = UInt32(SnapshotFixture.origin.timeIntervalSince1970 - 8 * 3600 - 1_199_145_600 - 180)

    /// The dashboard of a pump with no screen: its card shows everything the pump would, a temp rate with its
    /// percent and time left, a low cartridge by the gauge on the 200 U scale, charging and the pump's clock.
    @Test func mobiDashboard() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { mock in
            let pump = mock.pump
            pump.wallClockAtStart = Self.mobiClock
            pump.raisesNotices = true
            pump.tempRatePercent = 130
            pump.basalMilliunitsPerHour = 1040
            // Basal history, as a t:slim's: 0.8 U/h from before the window, then the 130% temp rate's 1.04 U/h.
            func rate(_ u: Float) -> [UInt8] {
                (0..<4).map { UInt8((u.bitPattern >> (8 * UInt32($0))) & 0xFF) } + [UInt8](repeating: 0, count: 12)
            }
            _ = pump.appendHistory(typeId: 3, at: Self.mobiClock - 4 * 3600, body: rate(0.8))
            _ = pump.appendHistory(typeId: 3, at: Self.mobiClock - 31 * 60, body: rate(1.04))
            pump.cartridgeFillStatus = 2
            pump.reservoirUnits = 35
            pump.charging = true
            pump.batteryPercent = 62
            pump.cgmSessionState = 2
            pump.cgmSensorType = 3
            pump.cgmSessionSeconds = 864_000
            pump.cgmSessionSecondsLeft = 400_000
            pump.alertBitmap = 0
        }
        // Every Details row, the cartridge's gauge among them.
        model.settings.detailsOrder = DetailsField.allIDs
        check("mobi", HomeView(model: model), height: 1950)
        // The Pump tab: insulin, what changes for a while, the pump's own settings and its sensor.
        check("mobi-pump", PumpTabView(model: model, navigation: AppNavigation()), height: 1500)
        check("mobi-pump-details", NavigationStack { PumpDetailsView(model: model) })
        check("mobi-pump-alerts-hub", NavigationStack { PumpAlertsHubView(model: model) })
        check("mobi-history", HistoryView(model: model))
        check("mobi-alerts", NavigationStack { AlertsSettingsView(model: model) }, height: 1200)
        check("mobi-alerts-low", NavigationStack { GlucoseAlertsView(model: model, topic: .low) }, height: 1100)
        check("mobi-alerts-sensor", NavigationStack { GlucoseAlertsView(model: model, topic: .sensor) })
        // The pump's G7 managed from the phone, its calibration, details and history, and its sensor type (not
        // offered while the G7 runs), with the way to the backup CGM.
        check("mobi-cgm", NavigationStack { PumpCGMView(model: model) }, height: 1050)
        check("mobi-cartridge", NavigationStack { ChangeCartridgeView(model: model) })
        check("mobi-focus", NavigationStack { FocusShortcutsView(model: model) })
        check("mobi-temp-rate-running", NavigationStack { TempBasalView(model: model) })
    }

    /// Each step of a cartridge change that waits for the user, and the end, with insulin still stopped.
    @Test func mobiCartridgeSteps() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { $0.pump.wallClockAtStart = Self.mobiClock }
        let steps: [(String, CartridgeStepsView.Step)] = [
            ("stop", .stopInsulin), ("take-off", .disconnect), ("swap", .removeInstall), ("tubing", .connectTubing),
            ("hold", .pressAndHold), ("drops", .fillingStopped), ("cannula", .cannulaAmount),
            ("cannula-filling", .cannulaFilling)
        ]
        for (name, step) in steps {
            check(
                "step-\(name)",
                NavigationStack { CartridgeStepsView(model: model, flow: .whole, start: step) { _ in } }
                    .environment(\.cartridgeStepsStandStill, true))
        }
        // The largest text: the words come first and nothing is cut; the drawing is below them.
        check(
            "step-drops-largest",
            NavigationStack { CartridgeStepsView(model: model, flow: .whole, start: .fillingStopped) { _ in } }
                .environment(\.cartridgeStepsStandStill, true).environment(\.dynamicTypeSize, .accessibility5),
            height: 1500)
        check(
            "step-finish",
            NavigationStack {
                CartridgeStepsView(
                    model: model, flow: .whole, start: .finish,
                    finished: [
                        PumpTherapyCopy.cartridgeChanged, PumpTherapyCopy.tubingFilled, PumpTherapyCopy.cannulaFilled
                    ]
                ) { _ in }
            })
    }

    /// A bolus running, on the Bolus tab: what it is doing and a Cancel that says so.
    @Test func bolusRunning() async {
        let model = await SnapshotFixture.model { $0.pump.startBolus(id: 12, milliunits: 5000) }
        #expect(BolusCancelButtons.shows(model))
        check("running", BolusTabView(model: model))
    }

    /// The largest text: a row's name goes above its value, so no word breaks and the whole dose shows.
    @Test func bolusLargestText() async {
        let model = await SnapshotFixture.model()
        check(
            "largest", NavigationStack { BolusEntryView(model: model) }.environment(\.dynamicTypeSize, .accessibility5),
            height: 1500)
    }

    /// Insulin stopped: said on Home, on the Bolus tab, whose Review waits, and on the Pump tab, which resumes it.
    @Test func mobiInsulinStopped() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.suspended = true
            mock.pump.alertBitmap = 0
        }
        #expect(model.insulinIsStopped)
        check("stopped-home", HomeView(model: model), height: 1300)
        check("stopped-bolus", NavigationStack { BolusEntryView(model: model) })
        check("stopped-pump", PumpTabView(model: model, navigation: AppNavigation()), height: 1500)
        // View only: the Bolus tab stays, and says why.
        model.settings.phoneReadOnly = true
        check("view-only", BolusTabView(model: model))
    }

    /// The Temp Rate screen before a start: 100 % for 15 minutes, and the profile's basal over that time.
    @Test func mobiTempRate() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
        }
        // The covered time starts at the pump's clock once it is read, and at the phone's until then: wait for the
        // read, so the image doesn't depend on how far the launch got.
        for _ in 0..<60 where model.pumpDisplay(now: model.now).pumpMinuteOfDay == nil { await mock.run(model, for: 1) }
        #expect(model.pumpDisplay(now: model.now).pumpMinuteOfDay != nil)
        check("mobi-temp-rate", NavigationStack { TempBasalView(model: model) })
    }

    /// With no sensor session running: the CGM settings with Change Sensor Type open, and a card per sensor type
    /// the pump's Dexcom feature set names, with the pump's G6 marked.
    @Test func mobiSensorType() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.cgmSessionState = 0
            mock.pump.cgmSensorType = 1
        }
        // The read waits on the pump, whose clock moves only when run.
        var done = false
        Task { @MainActor in
            await model.refreshPumpSensorOptions()
            done = true
        }
        for _ in 0..<60 where !done { await mock.run(model, for: 1) }
        #expect(model.cgmSensorChoices == [.g6, .g7])
        check("mobi-cgm-stopped", NavigationStack { PumpCGMView(model: model) }, height: 1300)
        check("mobi-sensor-type", NavigationStack { SelectCGMSensorView(model: model) })
    }

    /// A stopped G7 whose pairing code the pump holds: the CGM settings with Rejoin G7 offered, and its screen
    /// showing the code it sends.
    @Test func mobiRejoinG7() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.cgmSessionState = 0
            mock.pump.cgmSensorType = 3
            mock.pump.storedG7PairingCode = "5172"
        }
        // The read waits on the pump, whose clock moves only when run.
        var done = false
        Task { @MainActor in
            await model.refreshStoredG7PairingCode()
            done = true
        }
        for _ in 0..<60 where !done { await mock.run(model, for: 1) }
        #expect(model.canRejoinG7)
        check("mobi-cgm-rejoin", NavigationStack { PumpCGMView(model: model) }, height: 1300)
        check("mobi-rejoin-g7", NavigationStack { RejoinG7View(model: model) { _ in } })
    }

    /// A G7 three days into its session, with a calibration and an alert in the pump's history: Calibrate CGM with
    /// its entry, the CGM details as the pump reports them, and the CGM history.
    @Test func mobiCGMScreens() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { mock in
            let pump = mock.pump
            pump.wallClockAtStart = Self.mobiClock
            pump.cgmSessionState = 2
            pump.cgmSensorType = 3
            pump.cgmSessionSeconds = 864_000
            pump.cgmSessionSecondsLeft = 600_000
            pump.cgmSensorStartedAt = Self.mobiClock - 3 * 86_400
            pump.cgmLastCalibrationAt = Self.mobiClock - 5400
            // CGM Calibration G7 (438), 132 mg/dL, and CGM Alert Activated B (369), a rise alert (5).
            _ = pump.appendHistory(typeId: 438, at: Self.mobiClock - 5400, body: [132, 0, 0, 0])
            _ = pump.appendHistory(typeId: 369, at: Self.mobiClock - 1800, body: [5])
        }
        check("mobi-cgm-calibrate", NavigationStack { CGMCalibrateView(model: model) })
        check("mobi-cgm-details", NavigationStack { CGMInfoView(model: model) })
        check("mobi-cgm-history", NavigationStack { CGMHistoryView(model: model) })
    }

    /// Control-IQ on with Sleep running: the Pump tab's Exercise and Sleep switches and its sleep schedules
    /// entry, the two slots, the first slot's details, and the dashboard's plain Sleep mark, with no wand since
    /// faBolus didn't start it.
    @Test func mobiControlIQActivities() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.controlIQEnabled = true
            mock.pump.controlIQUserMode = 1
            mock.pump.cgmSessionState = 2
            mock.pump.sleepSchedules[1] = (true, 0x60, 13 * 60, 15 * 60)
        }
        check("mobi-pump-control-iq", PumpTabView(model: model, navigation: AppNavigation()), height: 1500)
        check("mobi-sleep-schedules", NavigationStack { SleepSchedulesView(model: model) })
        check("mobi-sleep-schedule", NavigationStack { SleepScheduleDetailView(model: model, slot: 0) })
        check("mobi-activity", HomeView(model: model), height: 1950)
    }

    /// Exercise a Shortcut started: the dashboard's pump card marks it on the Control-IQ row.
    @Test func mobiAutomationMark() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.controlIQEnabled = true
            mock.pump.cgmSessionState = 2
        }
        model.settings.controlIQFollowsFocus = true
        let run = Task { await model.runControlIQShortcut(.exercise, on: true) }
        await mock.run(model, for: 10)
        _ = await run.value
        check("mobi-automation", HomeView(model: model), height: 1950)
    }

    /// The steps for an Apple Watch workout automation, for a Focus, and what Siri answers.
    @Test func mobiShortcutsGuide() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { $0.pump.wallClockAtStart = Self.mobiClock }
        check("mobi-workouts", NavigationStack { WorkoutsGuideView() })
        check("mobi-focus-setup", NavigationStack { FocusSetupView(model: model) })
        check("mobi-siri", NavigationStack { SiriGuideView(model: model) })
    }

    /// The personal profiles screens: the list with the active one marked, a profile's segments, basal per day and
    /// bolus settings, a segment, the bolus settings, and naming a new profile.
    @Test func mobiProfiles() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.profiles = [
                ScriptedProfile(
                    segments: [
                        ScriptedProfile.Segment(startMinute: 0),
                        ScriptedProfile.Segment(
                            startMinute: 6 * 60, basalMilliunitsPerHour: 1_150, carbRatioMilli: 8_500)
                    ]),
                ScriptedProfile(id: 2, name: "Weekend", insulinDurationMinutes: 240)
            ]
        }
        Task { await model.watchProfiles(true) }
        await mock.run(model, for: 10)
        check("mobi-profiles", NavigationStack { ProfilesView(model: model) })
        check("mobi-profile", NavigationStack { ProfileDetailView(model: model, profileID: 1) })
        check(
            "mobi-profile-segment",
            NavigationStack { ProfileSegmentView(model: model, profileID: 1, index: 1) { _ in } })
        check(
            "mobi-profile-bolus", NavigationStack { ProfileBolusSettingsView(model: model, profileID: 1) { _ in } })
        check("mobi-profile-name", NavigationStack { ProfileNameView(model: model, mode: .new) })
    }

    /// The pump's alerts and reminders as the pump reports them: the alerts with Auto-Off on, a reminder of each
    /// kind, a meal-bolus pump reminder and the site change reminder.
    @Test func mobiPumpAlerts() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            let pump = mock.pump
            pump.wallClockAtStart = Self.mobiClock
            pump.autoOffEnabled = true
            pump.reminders[0] = (enabled: true, frequency: 15, start: 0, end: 0, days: 0)
            pump.reminders[3] = (enabled: true, frequency: 0, start: 7 * 60, end: 9 * 60, days: 0x1F)
            pump.reminders[2] = (enabled: true, frequency: 20 * 60, start: 0, end: 0, days: 0)
        }
        await model.refreshPumpAlerts()
        await mock.run(model, for: 3)
        // The read above stands for the one each screen asks for as it opens.
        let since = Date.distantPast
        check("mobi-pump-alerts", NavigationStack { PumpAlertsView(model: model, readSince: since) }, height: 1300)
        check(
            "mobi-glucose-reminder",
            NavigationStack { GlucoseReminderView(model: model, kind: .low, readSince: since) })
        check("mobi-meal-reminder", NavigationStack { MealReminderView(model: model, index: 0, readSince: since) })
        check("mobi-site-reminder", NavigationStack { SiteReminderView(model: model, readSince: since) })
    }

    /// The pump's CGM alerts: the list with its word on faBolus's own alerts, and one screen of each kind.
    @Test func mobiPumpCGMAlerts() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            let pump = mock.pump
            pump.wallClockAtStart = Self.mobiClock
            pump.cgmLowAlert = (enabled: true, mgdl: 70, repeatMinutes: 30)
            pump.cgmFallAlert = (enabled: true, rate: 2)
        }
        await model.refreshPumpCGMAlerts()
        await mock.run(model, for: 3)
        // The read above stands for the one each screen asks for as it opens.
        let since = Date.distantPast
        check("mobi-cgm-alerts", NavigationStack { PumpCGMAlertsView(model: model, readSince: since) })
        check(
            "mobi-cgm-low-alert", NavigationStack { CGMGlucoseAlertView(model: model, kind: .low, readSince: since) })
        check(
            "mobi-cgm-fall-alert", NavigationStack { CGMRateAlertView(model: model, kind: .fall, readSince: since) })
        check("mobi-cgm-out-of-range-alert", NavigationStack { CGMOutOfRangeAlertView(model: model, readSince: since) })
    }

    /// The pump's sounds and snooze as the pump reports them: the alarms on vibrate, the CGM alerts repeating lows,
    /// a 20-minute snooze, and the word that faBolus's own alerts keep their sounds.
    @Test func mobiPumpSounds() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            let pump = mock.pump
            pump.wallClockAtStart = Self.mobiClock
            pump.sounds.alarms = 3
            pump.cgmSound = 3
            pump.snooze = (enabled: true, minutes: 20)
        }
        await model.refreshPumpSounds()
        await mock.run(model, for: 3)
        check("mobi-pump-sounds", NavigationStack { PumpSoundsView(model: model, readSince: .distantPast) })
    }

    /// The delivery limits: the max bolus and basal limit as the pump reports them, and the profiles' highest basal
    /// below which the limit can't go.
    @Test func mobiDeliveryLimits() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.maxBolusSettingMilliunits = 12_000
            mock.pump.basalLimitMilliunits = 2_750
            mock.pump.profiles = [
                ScriptedProfile(),
                ScriptedProfile(
                    id: 2, name: "Weekend",
                    segments: [ScriptedProfile.Segment(startMinute: 0, basalMilliunitsPerHour: 1_350)])
            ]
        }
        Task { await model.watchProfiles(true) }
        await mock.run(model, for: 10)
        check("mobi-delivery-limits", NavigationStack { DeliveryLimitsView(model: model) })
    }

    /// Control-IQ's settings as the pump reports them: on, with the weight (kilograms beside it) and total daily
    /// insulin; and off, the values hidden until it is turned on.
    @Test func mobiControlIQSettings() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.controlIQEnabled = true
            mock.pump.controlIQWeight = 154
            mock.pump.controlIQTotalDailyInsulin = 42
        }
        Task { await model.watchProfiles(true) }
        await mock.run(model, for: 10)
        check("mobi-control-iq", NavigationStack { ControlIQSettingsView(model: model) })
        let off = await SnapshotFixture.model(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.controlIQWeight = 154
            mock.pump.controlIQTotalDailyInsulin = 42
        }
        check("mobi-control-iq-off", NavigationStack { ControlIQSettingsView(model: off) })
    }

    /// The pump button's quick bolus as the pump reports it: on in grams, 10 g a press; and off, the steps hidden
    /// until it is turned on.
    @Test func mobiQuickBolus() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.quickBolusEnabled = true
            mock.pump.quickBolusType = 1
            mock.pump.quickBolusCarbsStep = 10_000
        }
        Task {
            await model.watchProfiles(true)
            await model.refreshQuickBolusSettings()
        }
        await mock.run(model, for: 10)
        check("mobi-quick-bolus", NavigationStack { QuickBolusView(model: model, readSince: .distantPast) })
        let (off, offMock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
        }
        Task { await off.refreshQuickBolusSettings() }
        await offMock.run(off, for: 10)
        check("mobi-quick-bolus-off", NavigationStack { QuickBolusView(model: off, readSince: .distantPast) })
    }

    /// The Debug menu's developer writes with the switch off: each button disabled, with the reason, and Fill Pump
    /// History Logs shown as not offered.
    @Test func mobiDebugWrites() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
        }
        check("mobi-debug-writes", NavigationStack { Form { DebugPumpWritesSection(model: model) } }, height: 1500)
    }

    /// A real malfunction with its name, code and support number; the twin beside an alarm left out.
    @Test func mobiMalfunction() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { mock in
            let pump = mock.pump
            pump.alertBitmap = 0
            pump.alarmBitmap = 1 << 5
            pump.highestAam = (9, 0x1234)
            pump.malfunctionBitmap = (1 << 5) | (1 << 9)
        }
        check("mobi-malfunction", NavigationStack { AlertsScreenView(model: model) }, height: 1400)
        // The full-screen message it brings up: what to do, the code and the number to call.
        if let alert = model.malfunctionScreen {
            check("mobi-malfunction-screen", MalfunctionScreen(alert: alert) {})
        } else {
            Issue.record("a Mobi's malfunction brought up no full-screen message")
        }
    }

    /// The information rows for a pump with no screen: its information screen as read, with each processor's
    /// software, About with its maker's user guide and the licence list, the list and an MIT licence, the chart's CGM
    /// alert levels setting, and an alarm full screen.
    @Test func mobiInfoRows() async {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { mock in
            mock.pump.wallClockAtStart = Self.mobiClock
            mock.pump.partNumber = 1_005_678
        }
        Task { await model.refreshPumpInfo() }
        await mock.run(model, for: 5)
        // Each processor's software is read once the connection's settings are, which can take a little longer.
        for _ in 0..<30 where model.pumpSoftwareVersions == nil { await mock.run(model, for: 1) }
        check("mobi-pump-info", NavigationStack { PumpInfoView(model: model) })
        check(
            "mobi-help",
            NavigationStack { HelpDataView(model: model, version: "1.2.3 (45)", build: "0123456789+") })
        check("licences", NavigationStack { SoftwareLicencesView() }, height: 1500)
        if let tandemKit = SoftwareLicences.components.first(where: { $0.name == "TandemKit" }) {
            check("licence-mit", NavigationStack { SoftwareLicenceView(component: tandemKit) }, height: 1400)
        }
        check(
            "mobi-display",
            NavigationStack { DisplaySettingsView(settings: model.settings, offersAlertLevels: true) }, height: 1000)
        let alarm = PumpAlert(
            id: 3, kind: .alarm, title: "Occlusion", detail: "Insulin can't flow. Check the infusion set and tubing.")
        check(
            "mobi-alarm-screen",
            AlarmScreen(alarm: FullScreenAlarm(identifier: AlertEngine.pumpAlertIdentifier(alarm), alert: alarm)) {})
        // The same with the pump not read since faBolus was closed.
        check(
            "mobi-alarm-screen-old",
            AlarmScreen(
                alarm: FullScreenAlarm(identifier: AlertEngine.pumpAlertIdentifier(alarm), alert: alarm),
                lastReport: .beforeLaunch
            ) {})
    }

    /// A paired Mobi on the FDA's recall list: the warning, and the way on.
    @Test func mobiRecall() async {
        let model = await SnapshotFixture.model(profile: .mobi()) { mock in
            mock.pump.serialNumber = 1_283_512
            mock.pump.alertBitmap = 0
            mock.pump.wallClockAtStart = Self.mobiClock
        }
        check("mobi-recall", HomeView(model: model), height: 2150)
    }

    /// Pairing where the build connects to a Mobi: the steps, and the help to unpair other apps and forget the pump
    /// in the iPhone's Bluetooth settings while none is found.
    @Test func mobiPairing() async {
        let model = await SnapshotFixture.model(paired: false, profile: .mobi())
        check("mobi-pairing", PairingSheet(model: model) {}, height: 1300)
    }
}
