import Foundation
import RemoteProtocol
import Testing

@testable import Alerts
@testable import RemoteHost
@testable import faBolusCore

/// The pump the status is composed for. The Mobi comes with a test-only support that also lets a remote
/// bolus it at API 3.8, so the watch's status runs on it; the app's build boluses a Mobi from the phone only.
enum ComposerPump: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case tslim, mobi

    /// The pump the fixtures below describe: a t:slim unless a test runs over both.
    @TaskLocal static var under = ComposerPump.tslim

    var testDescription: String { rawValue }

    var support: PumpSupport {
        // A remote boluses the Mobi too, so the status's gate runs over both pumps.
        self == .mobi
            ? PumpSupport(connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi], remoteDelivers: [.tslimX2, .mobi])
            : .thisBuild
    }

    var capabilities: PumpCapabilities {
        self == .mobi
            ? PumpCapabilities.derive(
                model: .mobi, apiVersion: PumpAPIVersion(major: 3, minor: 8), features: [], support: support)
            : .tslimX2
    }
}

@Suite struct StatusComposerTests {
    static let now = Date(timeIntervalSince1970: TimeInterval(GoldenFixtures.now))
    static var access: AccessPolicy.AccessContext {
        AccessPolicy.AccessContext(
            phoneReadOnly: false, remotesReadOnly: false, capabilities: ComposerPump.under.capabilities,
            garminBolusEnabled: true)
    }

    func observed<V>(_ v: V, age: TimeInterval) -> Observed<V> {
        Observed(v, measuredAt: Self.now.addingTimeInterval(-age), receivedAt: Self.now)
    }

    func compose(
        _ pump: PumpState, block: BolusBlock? = nil, alerts: [ActiveAlert] = [],
        access: AccessPolicy.AccessContext? = nil, provenance: GlucoseProvenance = .pump,
        autoCorrection: Date? = nil, historyBolus: RecordedBolus? = nil
    ) -> StatusPayload {
        StatusComposer.compose(
            StatusInputs(
                pump: pump, glucoseProvenance: provenance, access: access ?? Self.access, bolusBlock: block,
                alerts: alerts,
                lastAutoCorrection: autoCorrection, historyBolus: historyBolus, configRevision: "0123456789abcdef",
                remoteSizeLimitUnits: 5, now: Self.now, watchHandlesNoScreenPump: true))
    }

    /// The watch's Last bolus is the newer of the pump's status and its history, so a bolus given on the
    /// pump's own screen shows.
    @Test(arguments: ComposerPump.allCases) func theLastBolusIsTheNewerOfStatusAndHistory(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var pump = PumpState()
            let phone = DoseEntry(
                startDate: Self.now.addingTimeInterval(-3 * 3600), programmedUnits: 2, deliveredUnits: 2)
            pump.lastBolus = Observed(phone, measuredAt: phone.startDate, receivedAt: Self.now)
            let fromPump = RecordedBolus(at: Self.now.addingTimeInterval(-600), units: 1.25)
            let status = compose(pump, historyBolus: fromPump)
            #expect(status.lastBolusMilliunits?.value == 1250)
            #expect(status.lastBolusMilliunits?.at == Int(Self.now.addingTimeInterval(-600).timeIntervalSince1970))
            #expect(compose(pump).lastBolusMilliunits?.value == 2000)
            #expect(compose(PumpState(), historyBolus: fromPump).lastBolusMilliunits?.value == 1250)

            // A record dated ahead of the phone beyond clock skew is not shown; the status stands.
            let ahead = RecordedBolus(
                at: Self.now.addingTimeInterval(GlucoseFreshness.futureSkewTolerance + 60), units: 9)
            #expect(compose(pump, historyBolus: ahead).lastBolusMilliunits?.value == 2000)
        }
    }

    var connected: PumpState {
        var p = PumpState()
        p.link = .connected
        let mobi = ComposerPump.under == .mobi
        p.model = mobi ? .mobi : .tslimX2
        p.support = ComposerPump.under.support
        if mobi { p.apiVersion = observed(PumpAPIVersion(major: 3, minor: 8), age: 60) }
        return p
    }

    /// The last auto-correction goes as its own time; none known, or a time in the future beyond clock
    /// skew, goes as nothing.
    @Test(arguments: ComposerPump.allCases) func theLastAutoCorrectionIsSentOnlyWhenKnownAndBelievable(
        _ pump: ComposerPump
    ) {
        ComposerPump.$under.withValue(pump) {
            let at = Self.now.addingTimeInterval(-2700)
            #expect(compose(connected, autoCorrection: at).lastAutoCorrectionAt == Int(at.timeIntervalSince1970))
            #expect(compose(connected).lastAutoCorrectionAt == nil)
            #expect(compose(connected, autoCorrection: Self.now.addingTimeInterval(3600)).lastAutoCorrectionAt == nil)
            #expect(compose(connected, autoCorrection: Date(timeIntervalSince1970: 0)).lastAutoCorrectionAt == nil)
        }
    }

    /// A pump reading the pump flags goes with why, so the watch doses carbs only from it as the phone does;
    /// one it doesn't flag goes without.
    @Test(arguments: ComposerPump.allCases) func aFlaggedReadingSaysWhy(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            p.glucose = observed(PumpGlucose(mgdl: 142, trend: .rising), age: 80)
            // A Mobi sends no home-screen mirror: its reading is checked from the calculator snapshot instead,
            // so a mirror state kept from anywhere decides nothing, and with no snapshot it isn't checked yet.
            let mobi = pump == .mobi
            p.cgmDisplay = observed(PumpCGMDisplay(state: .noError, checkBG: true), age: 5)
            #expect(compose(p).glucose?.value.caution == (mobi ? .notRead : .checkBG))
            p.cgmDisplay = observed(PumpCGMDisplay(state: .warmingUp, checkBG: false), age: 5)
            #expect(compose(p).glucose?.value.caution == (mobi ? .notRead : .sensor))
            p.cgmDisplay = nil
            #expect(compose(p).glucose?.value.caution == .notRead)
            p.cgmDisplay = observed(PumpCGMDisplay(state: .noError, checkBG: false), age: 5)
            // With no calculator reply, or one without a reading, the phone has no reading to correct from.
            #expect(compose(p).glucose?.value.caution == .notRead)
            p.bolusCalculator = observed(
                BolusCalculatorSettings(
                    carbRatio: 10, correctionFactor: 40, targetMgdl: 110, maxBolusUnits: 25,
                    glucoseAutoFillAllowed: true),
                age: 5)
            #expect(compose(p).glucose?.value.caution == .notRead)
            // The snapshot's reading with the pump's auto-fill flag on clears it; with the flag off, carbs only.
            p.bolusCalculator?.value.reading = .init(mgdl: 142, measuredAt: Self.now.addingTimeInterval(-80))
            #expect(compose(p).glucose?.value.caution == nil)
            p.bolusCalculator?.value.glucoseAutoFillAllowed = false
            #expect(compose(p).glucose?.value.caution == .autoFillOff)
        }
    }

    /// Carbs off on the pump: the watch's food entry is units, and the carb ratio, unused, goes as 0.
    @Test(arguments: ComposerPump.allCases) func carbsOffGoesToTheWatch(_ pump: ComposerPump) throws {
        try ComposerPump.$under.withValue(pump) {
            var p = connected
            var settings = BolusCalculatorSettings(
                carbRatio: 10, correctionFactor: 40, targetMgdl: 110, maxBolusUnits: 25)
            p.bolusCalculator = observed(settings, age: 5)
            #expect(try #require(compose(p).calculator).value.carbsOff == false)
            settings.carbEntryEnabled = false
            settings.carbRatio = .nan
            p.bolusCalculator = observed(settings, age: 5)
            let calculator = try #require(compose(p).calculator).value
            #expect(calculator.carbsOff)
            #expect(calculator.carbRatioMilligramsPerUnit == 0)
        }
    }

    /// Each value keeps the time it was measured; the watch ages it itself.
    @Test(arguments: ComposerPump.allCases) func valuesCarryTheirMeasurementTimes(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            // From the backup source, as the arbiter labels a failover reading.
            p.glucose = observed(PumpGlucose(mgdl: 142, trend: .rising), age: 80)
            p.glucose?.source = .glucoseSource(id: "dexcom-share")
            p.insulinOnBoard = observed(1.25, age: 20)
            p.bolusCalculator = observed(
                BolusCalculatorSettings(carbRatio: 7.5, correctionFactor: 40, targetMgdl: 110, maxBolusUnits: 25),
                age: 20)
            p.basalDeliveryState = observed(.suspended, age: 40)
            let s = compose(p, provenance: .failover(sourceID: "dexcom-share", reason: .pumpStale))
            #expect(
                s.glucose == Timed(GlucoseReading(mgdl: 142, trend: .rising, backup: true), at: GoldenFixtures.now - 80)
            )
            #expect(s.insulinOnBoardMilliunits == Timed(1250, at: GoldenFixtures.now - 20))
            #expect(s.calculator?.value.carbRatioMilligramsPerUnit == 7500)
            #expect(s.calculator?.value.maxBolusMilliunits == 25_000)
            #expect(s.basal == Timed(.suspended, at: GoldenFixtures.now - 40))
            #expect(s.remoteLimitMilliunits == 5000)
            #expect(s.sentAt == GoldenFixtures.now)
        }
    }

    /// A temp rate goes with its percent once read, and Basal-IQ's suspension as its own reading, never as
    /// suspended, which would say a bolus can't go.
    @Test(arguments: ComposerPump.allCases) func aTempRateAndABasalIQSuspensionGoAsThemselves(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            p.basalDeliveryState = observed(.tempRate(unitsPerHour: 1.2, percent: 150), age: 40)
            #expect(
                compose(p).basal == Timed(.tempRate(milliunitsPerHour: 1200, percent: 150), at: GoldenFixtures.now - 40)
            )
            p.basalDeliveryState = observed(.tempRate(unitsPerHour: 1.2, percent: nil), age: 40)
            #expect(
                compose(p).basal == Timed(.tempRate(milliunitsPerHour: 1200, percent: nil), at: GoldenFixtures.now - 40)
            )
            p.basalDeliveryState = observed(.basalIQSuspended, age: 40)
            #expect(compose(p).basal == Timed(.basalIQSuspended, at: GoldenFixtures.now - 40))
        }
    }

    /// The CGM session's times go while a session runs, each as nothing when unset.
    @Test(arguments: ComposerPump.allCases) func theSessionTimesGoWhileASessionRuns(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            let started = Date(timeIntervalSince1970: TimeInterval(GoldenFixtures.now - 86400))
            p.cgmSessionTimes = observed(PumpCGMSessionTimes(sensorStarted: started, lastCalibration: nil), age: 40)
            p.cgmSessionActive = observed(true, age: 40)
            #expect(
                compose(p).cgmSession
                    == Timed(
                        CGMSessionTimes(startedAt: GoldenFixtures.now - 86400, lastCalibrationAt: nil),
                        at: GoldenFixtures.now - 40))
            p.cgmSessionActive = observed(false, age: 40)
            #expect(compose(p).cgmSession == nil)
        }
    }

    /// The session's end goes with the times, or without them, by the older read; none goes where the phone shows no
    /// time left.
    @Test(arguments: ComposerPump.allCases) func theSessionsEndGoesWhereThePhoneShowsIt(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            p.cgmSessionActive = observed(true, age: 40)
            p.cgmSession = observed(
                PumpCGMSession(
                    sensor: .g7, secondsRemaining: 86400, durationSeconds: 864_000, gracePeriod: false,
                    transmitterBattery: nil),
                age: 100)
            let end = p.cgmSessionEnd.flatMap(epoch)
            #expect(end != nil)
            #expect(
                compose(p).cgmSession?.value == CGMSessionTimes(startedAt: nil, lastCalibrationAt: nil, endsAt: end))
            #expect(compose(p).cgmSession?.at == GoldenFixtures.now - 100)
            let started = Date(timeIntervalSince1970: TimeInterval(GoldenFixtures.now - 86400))
            p.cgmSessionTimes = observed(PumpCGMSessionTimes(sensorStarted: started, lastCalibration: nil), age: 40)
            #expect(compose(p).cgmSession?.value.startedAt == GoldenFixtures.now - 86400)
            #expect(compose(p).cgmSession?.at == GoldenFixtures.now - 100)
            // An end read too long ago is left out, and doesn't age the times.
            p.cgmSession = p.cgmSession.map { observed($0.value, age: 3600) }
            #expect(compose(p).cgmSession?.value.endsAt == nil)
            #expect(compose(p).cgmSession?.at == GoldenFixtures.now - 40)
        }
    }

    /// The watch is told a cartridge's size only for a model whose size is known, and low only as the phone shows it:
    /// below the pump's own level on a t:slim, by the gauge on a Mobi.
    @Test func theCartridgesSizeAndLowComeFromThePump() {
        var p = connected
        p.model = .tslimX2
        p.reservoirUnits = observed(15, age: 40)
        #expect(compose(p).reservoirFullMilliunits == nil)
        #expect(!compose(p).reservoirLow)
        p.insulinLowThresholdUnits = observed(20, age: 40)
        #expect(compose(p).reservoirLow)
        p.model = .mobi
        #expect(compose(p).reservoirFullMilliunits == 200_000)
        #expect(!compose(p).reservoirLow, "a Mobi's low is its gauge's, not the threshold's")
        p.cartridgeGauge = observed(.low, age: 40)
        #expect(compose(p).reservoirLow)
        p.reservoirUnits = nil
        #expect(compose(p).reservoirFullMilliunits == nil && !compose(p).reservoirLow)
    }

    /// The Mac has no clock screen, and one from before a style would refuse every setting with it.
    @Test func theClockScreenGoesToTheWatchAlone() {
        var p = WatchPreferences()
        p.clock.analog = true
        p.clock.places["top"] = .init(item: "date", style: "line")
        let watch = ConfigComposer.compose(p, access: Self.access, freshness: .standard, surface: .garmin)
        #expect(watch.clock?.places[.top] == .init(.date, .line))
        #expect(ConfigComposer.compose(p, access: Self.access, freshness: .standard, surface: .mac).clock == nil)
    }

    /// The clock screen goes only once it differs from the usual one, without what this app doesn't know, and with
    /// the phone's window for what it reads less often.
    @Test func theClockScreenGoesAsChosen() {
        var p = WatchPreferences()
        func clock() -> ClockScreen? {
            ConfigComposer.compose(p, access: Self.access, freshness: .standard).clock
        }
        #expect(clock() == nil)
        p.clock.reservoirFullUnits = 300
        #expect(clock() == nil, "nothing shows the reservoir")
        p.clock.places["left"] = .init(item: "reservoir", style: "icon")
        p.clock.places["right"] = .init(item: "horoscope", style: "icon")
        p.clock.places["middle"] = .init(item: "iob", style: "icon")
        p.clock.places["bottom"] = .init(item: "iob", style: "neon")
        #expect(
            clock()
                == ClockScreen(
                    places: [
                        .top: .init(.date, .value), .left: .init(.reservoir, .icon), .bottom: .init(.iob, .both)
                    ], reservoirFullMilliunits: 300_000, settingsStaleMinutes: 15))
        p.clock.places = [:]
        #expect(clock()?.places.isEmpty == true)
        #expect(clock()?.analog == nil)
        // An analog face goes with the usual places too, and names this app doesn't know become the first of each.
        p.clock = WatchClockPreferences()
        p.clock.hands = "leaf"
        #expect(clock() == nil, "digital, whatever hands were chosen")
        p.clock.analog = true
        p.clock.dial = "sundial"
        p.clock.secondHand = true
        #expect(clock()?.places == ClockScreen.usualPlaces)
        #expect(clock()?.analog == .init(hands: .leaf, dial: .marks, secondHand: true, glucoseDial: false))
        p.clock.dial = "none"
        #expect(clock()?.analog?.dial == .blank)
        #expect(clock()?.bolus == nil)
        // A place for the bolus is enough to send the screen; one this app doesn't know is nowhere.
        p.clock = WatchClockPreferences()
        p.clock.bolusPlace = "middle"
        #expect(clock() == nil)
        p.clock.bolusPlace = "left"
        #expect(clock() == ClockScreen(places: ClockScreen.usualPlaces, settingsStaleMinutes: 15, bolus: .left))
        #expect(ConfigComposer.compose(p, access: Self.access, freshness: .standard).afterSend == nil)
        p.clockAfterBolus = true
        #expect(ConfigComposer.compose(p, access: Self.access, freshness: .standard).afterSend == .clock)
    }

    /// The pump's max basal goes as milliunits per hour with the time it was read: the golden status's
    /// `maxBasal`, which the watch's tests read. None reported goes as nothing.
    @Test(arguments: ComposerPump.allCases) func theMaxBasalGoesAsTheGoldenStatusCarriesIt(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            p.maxBasalUnitsPerHour = observed(3.0, age: 600)
            let s = compose(p)
            #expect(s.maxBasalMilliunitsPerHour == GoldenFixtures.status.maxBasalMilliunitsPerHour)
            #expect(s.maxBasalMilliunitsPerHour == Timed(3000, at: GoldenFixtures.now - 600))
            p.maxBasalUnitsPerHour = observed(2.95, age: 0)
            #expect(compose(p).maxBasalMilliunitsPerHour?.value == 2950)
            #expect(compose(connected).maxBasalMilliunitsPerHour == nil)
        }
    }

    /// A value dated in the future can't be trusted, so it isn't sent as current.
    @Test(arguments: ComposerPump.allCases) func aValueFromTheFutureIsLeftOut(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            p.insulinOnBoard = observed(1.0, age: -600)
            p.reservoirUnits = Observed(100, measuredAt: .distantPast, receivedAt: Self.now)
            let s = compose(p)
            #expect(s.insulinOnBoardMilliunits == nil)
            #expect(s.reservoirMilliunits == nil)
        }
    }

    @Test(arguments: ComposerPump.allCases) func unusableCalculatorSettingsAreLeftOut(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            p.bolusCalculator = observed(
                BolusCalculatorSettings(carbRatio: 0, correctionFactor: 40, targetMgdl: 110, maxBolusUnits: 25), age: 1)
            #expect(compose(p).calculator == nil)
        }
    }

    /// The status's gate is the composer's own availability check, so the watch's button and the phone's
    /// answer agree.
    @Test(arguments: ComposerPump.allCases) func theGateFollowsTheComposer(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            #expect(compose(connected).bolusBlock == nil)
            #expect(compose(PumpState()).bolusBlock == .pumpNotConnected)
            #expect(compose(connected, block: .unknownOutcome(since: Self.now)).bolusBlock == .outcomeUnknown)
            #expect(compose(connected, block: .bolusInProgress).bolusBlock == .bolusInProgress)
            #expect(compose(connected, block: .ledgerUnreadable).bolusBlock == .deliveryLocked)
            var off = Self.access
            off.garminBolusEnabled = false
            #expect(compose(connected, access: off).bolusBlock == .watchBolusOff)
            var readOnly = Self.access
            readOnly.remotesReadOnly = true
            #expect(compose(connected, access: readOnly).bolusBlock == .readOnly)
            // The app's build boluses a Mobi from a remote, at a version inside the API window, and not before its
            // version is known, whatever pump the test runs over.
            var mobi = connected
            mobi.model = .mobi
            mobi.support = .thisBuild
            mobi.apiVersion = observed(PumpAPIVersion(major: 3, minor: 8), age: 60)
            #expect(compose(mobi).bolusBlock == nil)
            mobi.apiVersion = nil
            #expect(compose(mobi).bolusBlock == .pumpCannotBolus)
            // Insulin stopped holds a bolus from a remote too, under a token every watch and Mac app already knows.
            var stopped = connected
            stopped.basalDeliveryState = observed(.suspended, age: 1)
            #expect(compose(stopped).bolusBlock == .pumpCannotBolus)
            #expect(compose(stopped, block: .unknownOutcome(since: Self.now)).bolusBlock == .outcomeUnknown)
            var loading = connected
            loading.cartridge = observed(CartridgeLoadState(rawValue: 1), age: 1)
            #expect(compose(loading).bolusBlock == .cartridgeNotReady)
        }
    }

    @Test(arguments: ComposerPump.allCases) func theActiveBolusIsSentWhoeverStartedIt(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            p.bolusState = observed(
                .inProgress(
                    DoseEntry(startDate: Self.now.addingTimeInterval(-30), programmedUnits: 4, deliveredUnits: 1.25)),
                age: 1)
            #expect(
                compose(p).activeBolus
                    == ActiveBolus(
                        requestedMilliunits: 4000, deliveredMilliunits: 1250, startedAt: GoldenFixtures.now - 30)
            )
        }
    }

    static func alert(
        _ id: String, _ severity: AlertSeverity, _ level: AlertInterruptionLevel, pump: PumpAlert? = nil
    ) -> ActiveAlert {
        ActiveAlert(
            AlertRequest(
                identifier: id, category: .pumpAlert, severity: severity, level: level, title: "T", body: "B",
                pumpAlert: pump))
    }

    /// An alert with words for the watch sends those; one without sends the phone's.
    @Test func theWatchGetsItsOwnWordsWhereTheAlertHasThem() {
        let short = ActiveAlert(
            AlertRequest(
                identifier: "bedtime.check", category: .bedtimeCheck, severity: .warning, level: .timeSensitive,
                title: "Before bed: 2 things", body: "A long sentence.\nAnother long sentence.",
                watchBody: "Short one\nShort two"))
        let items = StatusComposer.alertItems([short, Self.alert("plain", .warning, .active)])
        #expect(items.map(\.body) == ["Short one\nShort two", "B"])
    }

    /// The watch mirrors the phone's list, most severe first, capped at vibration; a malfunction is never
    /// offered as dismissable, and a pump alert is only when the session says it can be cleared remotely:
    /// one the phone may still try isn't.
    @Test func alertsAreMirroredInOrder() {
        let malfunction = PumpAlert(
            id: 4, kind: .alarm, title: "M", isDismissable: true, malfunctionCode: 4, remoteClear: .available)
        func alerts(_ clear: RemoteClear) -> [ActiveAlert] {
            [
                Self.alert("info", .info, .passive),
                Self.alert("crit", .critical, .timeSensitive, pump: malfunction),
                Self.alert(
                    "warn", .warning, .active, pump: PumpAlert(id: 2, kind: .alert, title: "L", remoteClear: clear))
            ]
        }
        let items = StatusComposer.alertItems(alerts(.available))
        #expect(items.map(\.id) == ["crit", "warn", "info"])
        #expect(items.map(\.intent) == [.alert, .alert, .quiet])
        #expect(items.map(\.dismissable) == [false, true, false])
        #expect(StatusComposer.alertItems(alerts(.tryable)).map(\.dismissable) == [false, false, false])
        #expect(StatusComposer.alertItems(alerts(.unavailable)).map(\.dismissable) == [false, false, false])
    }

    @Test(arguments: ComposerPump.allCases) func longTextIsCutToTheLimit(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var a = Self.alert("x", .info, .active)
            a.title = String(repeating: "t", count: 200)
            a.body = String(repeating: "b", count: 900)
            let item = StatusComposer.alertItems([a])[0]
            #expect(item.title.count == WireLimits.maxTitleLength)
            #expect(item.body.count == WireLimits.maxTextLength)
            #expect(RemoteMessage.receive(RemoteMessage.status(compose(connected, alerts: [a])).wire) != .unrecognized)
        }
    }

    /// What the composer builds always decodes on the other side.
    @Test(arguments: ComposerPump.allCases) func aComposedStatusIsAValidMessage(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = connected
            p.glucose = observed(PumpGlucose(mgdl: 38, trend: nil), age: 900)
            p.battery = observed(PumpBattery(percent: 140, isCharging: nil), age: 10)
            let status = compose(p, alerts: [Self.alert("a", .warning, .active)])
            #expect(RemoteMessage.receive(RemoteMessage.status(status).wire) == .message(.status(status)))
        }
    }
}

@Suite struct ConfigComposerTests {
    static var access: AccessPolicy.AccessContext { StatusComposerTests.access }

    /// Settings the watch can't use are corrected, never sent as they are.
    @Test(arguments: ComposerPump.allCases) func impossibleSettingsAreCorrected(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = WatchPreferences()
            p.screenOrder = ["bogus", "details", "details", "clock"]
            p.defaultScreen = "glance"
            p.watchChartRanges = [5, 6, 6]
            p.complicationSlots = ["basal", "iob", "reservoir", "battery"]
            p.complicationLabels = false
            p.bolusMode = "extended"
            p.glucosePlotFloor = 50
            p.glucosePlotFloorSmall = 40
            p.glucosePlotCeilingSmall = 350
            p.glucosePlotStyle = "bars"
            let c = ConfigComposer.compose(p, access: Self.access, freshness: .standard)
            #expect(c.screenOrder == [.details, .clock])
            #expect(c.defaultScreen == .details)
            #expect(c.chartHours == [6])
            #expect(c.complicationSlots == [.basal, .iob, .reservoir])
            #expect(c.complicationLabels == false)
            #expect(c.defaultBolusMode == .carbs)
            #expect(c.plotFloorMgdl == 40)
            #expect(c.plotCeilingMgdl == 350)
            #expect(c.plotStyle == .dots)
            #expect(!c.autoAcceptCorrection)
            #expect(RemoteMessage.receive(RemoteMessage.config(c).wire) == .message(.config(c)))
            p.autoAcceptCorrection = true
            let on = ConfigComposer.compose(p, access: Self.access, freshness: .standard)
            #expect(on.autoAcceptCorrection)
            #expect(RemoteMessage.receive(RemoteMessage.config(on).wire) == .message(.config(on)))
            #expect(!on.muteOneWayNotice)
            p.muteOneWayNotice = true
            let muted = ConfigComposer.compose(p, access: Self.access, freshness: .standard)
            #expect(muted.muteOneWayNotice)
            #expect(RemoteMessage.receive(RemoteMessage.config(muted).wire) == .message(.config(muted)))
            #expect(muted.oddCarbs == nil)
            p.oddCarbs = OddCarbs(rounding: .down)
            let tia = ConfigComposer.compose(p, access: Self.access, freshness: .standard)
            #expect(tia.oddCarbs == .down)
            #expect(RemoteMessage.receive(RemoteMessage.config(tia).wire) == .message(.config(tia)))
            p.oddCarbs = OddCarbs(rounding: .up)
            #expect(ConfigComposer.compose(p, access: Self.access, freshness: .standard).oddCarbs == .up)
        }
    }

    @Test(arguments: ComposerPump.allCases) func anEmptyLayoutFallsBackToTheDefault(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = WatchPreferences()
            p.screenOrder = []
            p.watchChartRanges = []
            let c = ConfigComposer.compose(p, access: Self.access, freshness: .standard)
            #expect(c.screenOrder == [.glance, .alerts, .history, .details])
            #expect(c.chartHours == WatchConfig.allowedChartHours)
        }
    }

    /// The watch's staleness is the phone's own freshness windows, in whole minutes rounded down and clamped:
    /// never current on the watch for longer than on the phone.
    @Test(arguments: ComposerPump.allCases) func theWatchsStalenessFollowsThePhonesFreshness(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            let p = WatchPreferences()
            var f = FreshnessThresholds(glucoseStaleAfter: 10 * 60, glucoseHideAfter: 30 * 60)
            var c = ConfigComposer.compose(p, access: Self.access, freshness: f)
            #expect(c.glucoseStaleMinutes == 10)
            #expect(c.glucoseHideDelayMinutes == 20)
            f.glucoseHideAfter = nil
            #expect(ConfigComposer.compose(p, access: Self.access, freshness: f).glucoseHideDelayMinutes == nil)
            f.glucoseStaleAfter = .nan
            c = ConfigComposer.compose(p, access: Self.access, freshness: f)
            #expect(c.glucoseStaleMinutes == 0)
            f.glucoseStaleAfter = 90
            #expect(ConfigComposer.compose(p, access: Self.access, freshness: f).glucoseStaleMinutes == 1)
            f.glucoseStaleAfter = 30
            #expect(ConfigComposer.compose(p, access: Self.access, freshness: f).glucoseStaleMinutes == 0)
            f.glucoseStaleAfter = 600 * 60
            #expect(ConfigComposer.compose(p, access: Self.access, freshness: f).glucoseStaleMinutes == 60)
        }
    }

    /// Whether the watch may bolus is the access the phone enforces, not a copy of it.
    @Test(arguments: ComposerPump.allCases) func bolusingOnTheWatchIsTheAccessThePhoneEnforces(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var access = Self.access
            #expect(ConfigComposer.compose(WatchPreferences(), access: access, freshness: .standard).bolusEnabled)
            access.garminBolusEnabled = false
            access.remotesReadOnly = true
            let c = ConfigComposer.compose(WatchPreferences(), access: access, freshness: .standard)
            #expect(!c.bolusEnabled)
            #expect(c.readOnly)
            // The phone's own read-only mode isn't the watch's setting; the gate in the status carries it.
            access = Self.access
            access.phoneReadOnly = true
            #expect(!ConfigComposer.compose(WatchPreferences(), access: access, freshness: .standard).readOnly)
        }
    }

    /// The IOB and settings windows the watch's calculator and slots use are the phone's.
    @Test(arguments: ComposerPump.allCases) func theWatchsInputWindowsAreThePhones(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            let f = FreshnessThresholds(
                insulinOnBoardStaleAfter: 4 * 60, therapyStaleAfter: 20 * 60, pumpStatusStaleAfter: 30 * 60)
            let c = ConfigComposer.compose(WatchPreferences(), access: Self.access, freshness: f)
            #expect(c.iobStaleMinutes == 4)
            #expect(c.therapyStaleMinutes == 20)
            #expect(c.pumpStatusStaleMinutes == 30)
            #expect(
                ConfigComposer.compose(WatchPreferences(), access: Self.access, freshness: .standard)
                    .glucoseIncludableMinutes == 15)
            let unusable = FreshnessThresholds(insulinOnBoardStaleAfter: -1, therapyStaleAfter: 45)
            let none = ConfigComposer.compose(WatchPreferences(), access: Self.access, freshness: unusable)
            #expect(none.iobStaleMinutes == 0)
            #expect(none.therapyStaleMinutes == 0)
        }
    }

    /// The constants the watch keeps its own copy of are the phone's: a change here fails until the contract
    /// file, and with it the watch's test, follows.
    @Test func theSharedConstantsAreThePhones() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RemoteProtocol/contract/shared_constants.json")
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [String: Int]])
        #expect(
            object["glucoseBands"] == [
                "low": GlucoseThresholds.low, "high": GlucoseThresholds.high, "veryHigh": GlucoseThresholds.veryHigh
            ])
        #expect(object["calculatorGlucose"] == ["min": CalculatorGlucose.minimum, "max": CalculatorGlucose.maximum])
    }

    /// The default preferences are the golden config.
    @Test(arguments: ComposerPump.allCases) func theDefaultsAreTheGoldenConfig(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            #expect(
                ConfigComposer.compose(WatchPreferences(), access: Self.access, freshness: .standard)
                    == GoldenFixtures.config)
        }
    }

    @Test(arguments: ComposerPump.allCases) func theUnitsStepIsExact(_ pump: ComposerPump) {
        ComposerPump.$under.withValue(pump) {
            var p = WatchPreferences()
            p.bolusIncrementUnits = 0.1
            #expect(ConfigComposer.compose(p, access: Self.access, freshness: .standard).unitsStepMilliunits == 100)
        }
    }
}

@Suite struct ComposerReviewTests {
    /// One value outside what the message allows is left out; the rest of the status still reads.
    @Test func anOutOfRangeValueIsLeftOutNotSent() {
        let t = StatusComposerTests()
        var p = t.connected
        p.glucose = t.observed(PumpGlucose(mgdl: 1023, trend: nil), age: 10)
        p.battery = t.observed(PumpBattery(percent: 140, isCharging: true), age: 10)
        p.bolusCalculator = t.observed(
            BolusCalculatorSettings(carbRatio: 10, correctionFactor: 4000, targetMgdl: 110, maxBolusUnits: 25), age: 1)
        p.insulinOnBoard = t.observed(1, age: 10)
        let s = t.compose(p)
        #expect(s.glucose == nil)
        #expect(s.battery == nil)
        #expect(s.calculator == nil)
        #expect(s.insulinOnBoardMilliunits?.value == 1000)
        #expect(RemoteMessage.receive(RemoteMessage.status(s).wire) == .message(.status(s)))
    }

    /// Readings that share a second can't make a history the decoder rejects.
    @Test func historyFromDuplicateTimesStillReads() {
        let points = [
            HistoryPayload.Point(at: GoldenFixtures.now, mgdl: 120),
            HistoryPayload.Point(at: GoldenFixtures.now, mgdl: 121),
            HistoryPayload.Point(at: GoldenFixtures.now - 300, mgdl: 118), HistoryPayload.Point(at: 5, mgdl: 1)
        ]
        let h = HistoryPayload.newest(points, sentAt: GoldenFixtures.now)
        #expect(h.points.map(\.at) == [GoldenFixtures.now - 300, GoldenFixtures.now])
        #expect(RemoteMessage.receive(RemoteMessage.history(h).wire) == .message(.history(h)))
    }
}

@Suite struct ConfirmationTokenTests {
    /// Each confirmation kind has a wire token of its own and comes back as itself: a remote answers by token
    /// alone, so "limits not checked" and "max hourly bolus" must never share one.
    @Test func everyConfirmationKindHasItsOwnToken() {
        let tokens = DoseConfirmation.Kind.allCases.map(ConfirmationToken.init)
        #expect(Set(tokens).count == DoseConfirmation.Kind.allCases.count)
        for kind in DoseConfirmation.Kind.allCases { #expect(DoseConfirmation.Kind(ConfirmationToken(kind)) == kind) }
        #expect(ConfirmationToken(.bolusLimitsNotChecked) == .bolusLimitsNotChecked)
        #expect(ConfirmationToken(.bolusLimitsNotChecked) != .maxHourlyBolus)
    }
}
