import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The monitor over both pumps: the same pump states reach `PumpState` from a t:slim's reads (t:connect's
/// plan) and a Mobi's (Tandem's Mobi app's plan), each notice brings its plan's reads, a Mobi's missed notices
/// are covered by reading again, and a Mobi's malfunction twins are left out.
@MainActor
@Suite struct MobiMonitorTests {
    /// A rig whose pump answers every read the plan sends: P1's unsupported reads are a t:slim's quirk, not
    /// the plan's; the Mobi stays strict about what Tandem's Mobi app never sends.
    func heldRig(
        _ model: TestPump, configuration: PumpSession.Configuration = PumpSession.Configuration(),
        configure: @MainActor (ScriptedPump) -> Void = { _ in }
    ) async -> Rig {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                configure($0)
            }, configuration: configuration)
        await rig.startHeld()
        return rig
    }

    func count(_ rig: Rig, _ type: (some Message).Type) -> Int { rig.pump.arrivals(of: type).count }

    /// Reads `events` brings on `model`: each of `reads` once more, none of `notReads`.
    func expectNotice(
        _ model: TestPump, _ events: QualifyingEvent, reads: [any Message.Type], notReads: [any Message.Type] = [],
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let rig = await heldRig(model)
        let before = reads.map { rig.pump.arrivals(of: $0).count }
        let notBefore = notReads.map { rig.pump.arrivals(of: $0).count }
        rig.transport.qualifyingEvents(events)
        await rig.settle()
        for (type, was) in zip(reads, before) {
            #expect(rig.pump.arrivals(of: type).count == was + 1, "\(model): \(type)", sourceLocation: sourceLocation)
        }
        for (type, was) in zip(notReads, notBefore) {
            #expect(rig.pump.arrivals(of: type).count == was, "\(model): \(type)", sourceLocation: sourceLocation)
        }
    }

    // MARK: - The read plan comes from the capabilities

    @Test func eachModelsCapabilitiesNameItsReadPlan() {
        #expect(PumpCapabilities.tslimX2.readPlan == .tconnect)
        #expect(PumpCapabilities.mobi.readPlan == .mobi)
        #expect(PumpCapabilities.unknown.readPlan == .tconnect)
        // A Mobi at any API version and feature set keeps its plan; only the CGM form moves with the bit.
        let warm = PumpCapabilities.derive(
            model: .mobi, apiVersion: PumpAPIVersion(major: 3, minor: 8), features: [.dynamicCGMWarmUp])
        #expect(warm.readPlan == .mobi)
        #expect(warm.cgmStatusForm == .c)
        #expect(PumpCapabilities.mobi.cgmStatusForm == .b)
        #expect(PumpCapabilities.mobi.cartridgeFullScaleUnits == 200)
        #expect(PumpCapabilities.tslimX2.cartridgeFullScaleUnits == nil)
    }

    // MARK: - Per-notice reads, both pumps

    @Test func aBasalNoticeReadsTheBasalStatusAndTheTempRate() async {
        await expectNotice(
            .tslim, .basalChange,
            reads: [ControlIQIOBRequest.self, HomeScreenMirrorRequest.self, CurrentBasalStatusRequest.self],
            notReads: [TempRateStatusRequest.self])
        await expectNotice(
            .mobi, .basalChange, reads: [ControlIQIOBRequest.self, CurrentBasalStatusRequest.self],
            notReads: [HomeScreenMirrorRequest.self, TempRateRequest.self, TempRateStatusRequest.self])
        // With a temp rate running, the flags bring its TempRateStatus, once.
        let rig = await heldRig(.mobi)
        rig.pump.tempRatePercent = 120
        let before = count(rig, TempRateStatusRequest.self)
        rig.transport.qualifyingEvents(.basalChange)
        await rig.settle()
        #expect(count(rig, TempRateStatusRequest.self) == before + 1)
    }

    @Test func aHomeScreenNoticeReadsTheMirror() async {
        await expectNotice(.tslim, .homeScreenChange, reads: [HomeScreenMirrorRequest.self])
        // On a Mobi the mirror alone, as Tandem's Mobi app reads it on this bit.
        await expectNotice(
            .mobi, .homeScreenChange, reads: [HomeScreenMirrorRequest.self],
            notReads: [CurrentBasalStatusRequest.self, ControlIQInfoV2Request.self])
    }

    /// The mirror brings a Mobi its trend, its CGM's state and its status icons, as a t:slim; never the "+"
    /// before the units, which Tandem's Mobi app doesn't show.
    @Test(arguments: TestPump.allCases) func theMirrorBringsTheTrendAndTheCGMState(_ model: TestPump) async {
        let rig = await heldRig(model)
        rig.pump.trendIcon = 2
        // The first warm-up icon: the state that explains a missing number.
        rig.pump.cgmAlertIcon = 0
        rig.pump.insulinPlusIcon = true
        rig.transport.qualifyingEvents([.cgmChange, .homeScreenChange])
        await rig.settle()
        let state = await rig.session.state
        #expect(state.glucose?.value.trend != nil)
        #expect(state.cgmDisplay?.value.state == .warmingUp)
        #expect(state.statusIcons != nil)
        #expect((state.insulinPlus?.value == true) == (model == .tslim))
    }

    /// A Mobi's suspended state, as Tandem's Mobi app reads it: the basal status's suspended bit first, then the
    /// mirror's icon, which alone shows Basal-IQ's suspension and still shows a suspension the bit doesn't.
    @Test func aMobiIsSuspendedByItsFlagsThenItsIcon() async {
        let rig = await heldRig(.mobi)
        rig.pump.basalIcon = 4
        rig.pump.suspended = false
        rig.pump.basalMilliunitsPerHour = 800
        rig.transport.qualifyingEvents([.basalChange, .homeScreenChange])
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value == .suspended)
        rig.pump.basalIcon = 5
        rig.transport.qualifyingEvents(.homeScreenChange)
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value == .basalIQSuspended)
        rig.pump.suspended = true
        rig.pump.basalIcon = 0
        rig.transport.qualifyingEvents([.basalChange, .homeScreenChange])
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value == .suspended)
        rig.pump.suspended = false
        rig.transport.qualifyingEvents(.basalChange)
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value == .active(unitsPerHour: 0.8))
    }

    /// A CGM notice reads the mirror after the new reading on every pump, so a new reading has its own arrow at
    /// once, even with no home-screen bit raised: the last arrow was the earlier reading's.
    @Test(arguments: TestPump.allCases) func aNewReadingKeepsNoOlderArrow(_ model: TestPump) async {
        let rig = await heldRig(model)
        rig.pump.trendIcon = 2
        rig.transport.qualifyingEvents([.cgmChange, .homeScreenChange])
        await rig.settle()
        #expect(await rig.session.state.glucose?.value.trend != nil)
        let first = await rig.session.state.glucose?.value.trend
        rig.pump.glucose = (150, 10)
        rig.pump.trendIcon = 3
        rig.transport.qualifyingEvents(.cgmChange)
        await rig.settle()
        let reading = await rig.session.state.glucose?.value
        #expect(reading?.mgdl == 150)
        #expect(reading?.trend != nil)
        #expect(reading?.trend != first, "the new reading's own arrow, not the earlier one's")
        // A notice raising both reads the new reading before the mirror, so the mirror's arrow stays with it.
        rig.pump.glucose = (160, 5)
        rig.transport.qualifyingEvents([.cgmChange, .homeScreenChange])
        await rig.settle()
        let both = await rig.session.state.glucose?.value
        #expect(both?.mgdl == 160)
        #expect(both?.trend != nil)
    }

    /// A Mobi's arrow comes with the number on a new connection, not 20 s later when the timed reads go.
    @Test func theArrowComesBeforeTheConnectionHolds() async {
        // The same pump's reads are known to work by the record its first connection left.
        let first = await heldRig(.mobi)
        let rig = Rig(model: .mobi, record: first.store.load(), configure: { $0.trendIcon = 3 })
        await rig.start()
        await rig.untilConnected()
        await rig.run(for: 2)
        let glucose = await rig.session.state.glucose?.value
        #expect(glucose != nil && glucose?.trend != nil)
        #expect(await rig.session.state.reservoirUnits == nil, "the timed reads still wait")
        let mirrors = rig.pump.arrivals(of: HomeScreenMirrorRequest.self).count
        await rig.run(for: 25)
        #expect(rig.pump.arrivals(of: HomeScreenMirrorRequest.self).count == mirrors, "asked once")
    }

    /// A home-screen notice, then a CGM notice before its mirror has gone: the mirror read for the first goes out
    /// ahead of the new reading, so another follows it.
    @Test func aMirrorSentAheadOfTheReadingIsReadAgain() async {
        let rig = await heldRig(.mobi)
        rig.pump.trendIcon = 2
        rig.transport.qualifyingEvents([.cgmChange, .homeScreenChange])
        await rig.settle()
        let first = await rig.session.state.glucose?.value.trend
        rig.pump.glucose = (150, 10)
        rig.pump.trendIcon = 3
        // One read on the wire keeps the mirror waiting, so the CGM notice finds it queued and asks for no other.
        rig.transport.qualifyingEvents(.battery)
        rig.transport.qualifyingEvents(.homeScreenChange)
        rig.transport.qualifyingEvents(.cgmChange)
        await rig.settle()
        let reading = await rig.session.state.glucose?.value
        #expect(reading?.mgdl == 150)
        #expect(reading?.trend != nil && reading?.trend != first)
    }

    /// The same reading read again keeps its arrow, though the pump's clock, read again, places it a moment apart.
    @Test func theSameReadingKeepsItsArrow() {
        var state = PumpState()
        var alerts = PumpAlertLists()
        var basal = PumpBasalParts()
        let at = Date(timeIntervalSince1970: 1_790_000_000)
        state.glucose = Observed(PumpGlucose(mgdl: 140, trend: .up), measuredAt: at, receivedAt: at)
        for (shift, kept) in [(0.8, true), (-0.8, true), (300, false)] {
            var next = state
            _ = PumpReadings.apply(
                CurrentEGVGuiDataResponse(cargo: [0x00, 0x65, 0xCD, 0x1D, 140, 0, 1, 0]), to: &next, alerts: &alerts,
                basal: &basal,
                context: .init(
                    receivedAt: at,
                    anchor: PumpClockAnchor(pumpTime: 500_000_000, phoneTime: at.addingTimeInterval(shift)),
                    plan: .mobi))
            #expect((next.glucose?.value.trend == .up) == kept, "\(shift) s apart")
        }
    }

    /// A reading a dose's inputs bring gets its arrow once they are in.
    @Test func aReadingFromADosesInputsGetsItsArrowAfter() async {
        let rig = await heldRig(.mobi)
        rig.pump.glucose = (150, 10)
        rig.pump.trendIcon = 3
        _ = await rig.session.prepareDose()
        await rig.run(for: 1)
        let glucose = await rig.session.state.glucose?.value
        #expect(glucose?.mgdl == 150 && glucose?.trend != nil)
    }

    /// The phone's clock set back moves the reading and what was asked for it alike, so a later reading placed at the
    /// old time still gets its arrow.
    @Test func aPhoneClockSetBackLosesNoArrow() async {
        let rig = await heldRig(.mobi)
        rig.clock.setWallClock(by: -300)
        await rig.run(for: 1)
        let asked = await rig.session.arrowAskedForReading
        let reading = await rig.session.state.glucose?.measuredAt
        #expect(asked != nil && asked == reading)
    }

    /// No arrow is the pump's answer too: it isn't asked for again and again.
    @Test func aReadingWithNoArrowIsAskedForOnce() async {
        let rig = await heldRig(.mobi)
        rig.pump.glucose = (150, 10)
        rig.pump.trendIcon = 0
        let before = rig.pump.arrivals(of: HomeScreenMirrorRequest.self).count
        rig.transport.qualifyingEvents(.cgmChange)
        await rig.settle()
        #expect(await rig.session.state.glucose?.value.trend == nil)
        #expect(rig.pump.arrivals(of: HomeScreenMirrorRequest.self).count == before + 1)
    }

    /// A resume the pump reports, from faBolus or not, ends a suspension its home-screen icon still shows.
    @Test func aResumeNoticeEndsASuspensionTheIconStillShows() async {
        let rig = await heldRig(.mobi)
        rig.pump.suspended = true
        rig.pump.basalIcon = 4
        rig.transport.qualifyingEvents([.basalChange, .homeScreenChange])
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value == .suspended)
        rig.pump.suspended = false
        rig.transport.qualifyingEvents(.pumpResume)
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value.isSuspended == false)
    }

    /// A dose's inputs read no mirror on a Mobi, as Tandem's Mobi app reads none for a dose; a t:slim's do.
    @Test(arguments: TestPump.allCases) func aDosesInputsReadTheMirrorOnlyOnATslim(_ model: TestPump) async {
        let rig = await heldRig(model)
        let before = count(rig, HomeScreenMirrorRequest.self)
        _ = await rig.session.prepareDose()
        #expect(count(rig, HomeScreenMirrorRequest.self) - before == (model == .mobi ? 0 : 1))
    }

    /// On a Mobi, the limits and the quick bolus settings (PumpGlobals).
    @Test func aGlobalSettingsNoticeReadsTheLimitsOnlyOnAMobi() async {
        await expectNotice(
            .tslim, .globalPumpSettings, reads: [],
            notReads: [GlobalMaxBolusSettingsRequest.self, BasalLimitSettingsRequest.self, PumpGlobalsRequest.self])
        await expectNotice(
            .mobi, .globalPumpSettings,
            reads: [GlobalMaxBolusSettingsRequest.self, BasalLimitSettingsRequest.self, PumpGlobalsRequest.self])
    }

    @Test func aPumpingStatusNoticeReadsPumpStatusOnlyOnAMobi() async {
        await expectNotice(.tslim, .pumpingStatus, reads: [], notReads: [CurrentBolusStatusRequest.self])
        await expectNotice(.mobi, .pumpingStatus, reads: [PumpStatusRequest.self])
    }

    /// A change in what PumpStatus says is delivering reads the states faBolus shows from their own reads.
    @Test func aChangedPumpStatusReadsTheDeliveryStates() async {
        // The status reads on connecting read PumpStatus, so the first notice is judged against them.
        let rig = await heldRig(.mobi)
        #expect(count(rig, PumpStatusRequest.self) >= 1)
        let types: [any Message.Type] = [
            CurrentBasalStatusRequest.self, CurrentBolusStatusRequest.self, LoadStatusRequest.self
        ]
        let before = types.map { rig.pump.arrivals(of: $0).count }
        // Nothing changed: PumpStatus alone.
        rig.transport.qualifyingEvents(.pumpingStatus)
        await rig.settle()
        #expect(types.map { rig.pump.arrivals(of: $0).count } == before)
        // Suspended: the basal status, the bolus status and the load state follow.
        rig.pump.suspended = true
        rig.transport.qualifyingEvents(.pumpingStatus)
        await rig.settle()
        for (type, was) in zip(types, before) {
            #expect(rig.pump.arrivals(of: type).count == was + 1, "\(type)")
        }
        #expect(await rig.session.state.basalDeliveryState?.value == .suspended)
    }

    @Test func aSnoozeNoticeReadsTheSnoozeSettingsOnlyOnAMobi() async {
        await expectNotice(.tslim, .snoozeStatus, reads: [], notReads: [SnoozeSettingsRequest.self])
        let rig = await heldRig(.mobi)
        rig.pump.snooze = (true, 20)
        rig.transport.qualifyingEvents(.snoozeStatus)
        await rig.settle()
        #expect(await rig.session.state.alertSnooze?.value == PumpAlertSnooze(enabled: true, minutes: 20))
    }

    @Test func aMalfunctionNoticeReadsTheMalfunctionsOnBoth() async {
        await expectNotice(.tslim, .malfunction, reads: [MalfunctionStatusRequest.self])
        await expectNotice(.mobi, .malfunction, reads: [MalfunctionStatusRequest.self])
    }

    @Test func aControlIQNoticeReadsNoIOBOnAMobi() async {
        await expectNotice(.tslim, .controlIQInfo, reads: [ControlIQIOBRequest.self, ControlIQInfoV2Request.self])
        await expectNotice(
            .mobi, .controlIQInfo, reads: [ControlIQInfoV2Request.self], notReads: [ControlIQIOBRequest.self])
    }

    @Test func aBolusNoticeReadsTheLastBolusTooOnAMobi() async {
        await expectNotice(
            .tslim, .bolusChange, reads: [CurrentBolusStatusRequest.self], notReads: [LastBolusStatusV3Request.self])
        await expectNotice(.mobi, .bolusChange, reads: [CurrentBolusStatusRequest.self, LastBolusStatusV3Request.self])
    }

    @Test func aCGMNoticeReadsTheCGMStatusInTheModelsForm() async {
        await expectNotice(.tslim, .cgmChange, reads: [CGMStatusRequest.self, CurrentEGVGuiDataRequest.self])
        await expectNotice(
            .mobi, .cgmChange, reads: [CgmStatusV2Request.self, CurrentEGVGuiDataRequest.self],
            notReads: [CGMStatusRequest.self, TimeSinceResetRequest.self])
    }

    @Test func aResumeNoticeReadsNoGlucoseOnAMobi() async {
        await expectNotice(.tslim, .pumpResume, reads: [InsulinStatusRequest.self, CurrentEGVGuiDataRequest.self])
        await expectNotice(
            .mobi, .pumpResume, reads: [InsulinStatusRequest.self, CurrentBasalStatusRequest.self],
            notReads: [CurrentEGVGuiDataRequest.self])
    }

    // MARK: - Status, both pumps

    @Test(arguments: TestPump.allCases) func aSuspensionShowsFromEachModelsRead(_ model: TestPump) async {
        let rig = await heldRig(model)
        // A t:slim shows it in its mirror's basal icon, a Mobi in its basal status's flags.
        rig.pump.basalIcon = 4
        rig.pump.suspended = true
        rig.transport.qualifyingEvents([.pumpSuspend, .basalChange, .homeScreenChange])
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value == .suspended)
    }

    @Test(arguments: TestPump.allCases) func aTempRateShowsWithItsPercent(_ model: TestPump) async {
        let rig = await heldRig(model)
        rig.pump.basalIcon = 2
        rig.pump.tempRatePercent = 150
        rig.pump.basalMilliunitsPerHour = 1200
        rig.transport.qualifyingEvents([.basalChange, .homeScreenChange])
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value == .tempRate(unitsPerHour: 1.2, percent: 150))
        let rate = await rig.session.state.tempRate?.value ?? nil
        if model == .mobi {
            // TempRateStatus gives its end too: started a minute ago, for 30 minutes.
            let left = rate?.endsAt.map { $0.timeIntervalSince(rig.clock.date) }
            #expect(rate?.percent == 150)
            #expect(left.map { abs($0 - 29 * 60) < 5 } == true)
        } else {
            #expect(rate == nil)
        }
        // The temp rate ends: the flags (or the icon) stop showing it, and its end goes with it.
        rig.pump.basalIcon = 0
        rig.pump.tempRatePercent = nil
        rig.transport.qualifyingEvents([.basalChange, .homeScreenChange])
        await rig.settle()
        #expect(await rig.session.state.basalDeliveryState?.value == .active(unitsPerHour: 1.2))
        #expect((await rig.session.state.tempRate?.value ?? nil) == nil)
    }

    @Test(arguments: TestPump.allCases) func theCartridgeGaugeComesFromAMobisFillStatus(_ model: TestPump) async {
        // The level's notice brings the read; the status changes with the level.
        let rig = await heldRig(model, configure: { $0.raisesNotices = true })
        rig.pump.cartridgeFillStatus = 2
        rig.pump.reservoirUnits = 30
        await rig.settle()
        let state = await rig.session.state
        #expect(state.reservoirUnits?.value == 30)
        #expect(state.cartridgeGauge?.value == (model == .mobi ? .low : nil))
        rig.pump.cartridgeFillStatus = 3
        rig.pump.reservoirUnits = 0
        await rig.settle()
        #expect(await rig.session.state.cartridgeGauge?.value == (model == .mobi ? .empty : nil))
    }

    @Test(arguments: TestPump.allCases) func chargingIsAnyNonzeroChargingByte(_ model: TestPump) async {
        let rig = await heldRig(model, configure: { $0.raisesNotices = true })
        rig.pump.charging = true
        rig.pump.batteryPercent = 55
        await rig.settle()
        let battery = await rig.session.state.battery?.value
        #expect(battery == PumpBattery(percent: 55, isCharging: true))
    }

    @Test func aMobiReadsCGMStatusCOnlyWithTheWarmUpBit() async {
        let plain = await heldRig(
            .mobi,
            configure: {
                $0.cgmSessionState = 2
                $0.cgmSensorType = 3
            })
        await plain.run(for: 21 * 60, step: 10)
        #expect(count(plain, CGMStatusCRequest.self) == 0)
        #expect(count(plain, CgmStatusV2Request.self) > 0)
        #expect(count(plain, PumpFeaturesV2Request.self) >= 1)

        let warm = await heldRig(
            .mobi,
            configure: {
                $0.dynamicCGMWarmUp = true
                $0.cgmSensorType = 3
            })
        await warm.run(for: 21 * 60, step: 10)
        #expect(count(warm, CGMStatusCRequest.self) > 0)
        #expect(await warm.session.state.features?.value == [.dynamicCGMWarmUp])
        #expect(await warm.session.state.cgmSession?.value.sensor == .g7)
        #expect(await warm.session.state.capabilities.cgmStatusForm == .c)
        // A t:slim is never asked its feature sets.
        let tslim = await heldRig(.tslim)
        await tslim.run(for: 21 * 60, step: 10)
        #expect(count(tslim, PumpFeaturesV2Request.self) == 0)
        #expect(count(tslim, CGMStatusCRequest.self) == 0)
    }

    @Test(arguments: TestPump.allCases) func aMobiShowsItsLastBolusClockAndMaxBolus(_ model: TestPump) async {
        let rig = await heldRig(model, configure: { $0.raisesNotices = true })
        rig.pump.startBolus(id: 40, milliunits: 1000)
        await rig.run(for: 120, step: 2)
        await rig.settle()
        let state = await rig.session.state
        if model == .mobi {
            #expect(state.lastBolus?.value.syncIdentifier == "40")
            #expect(state.lastBolus?.value.deliveredUnits == 1.0)
            #expect(state.pumpTime.map { abs(Int64($0.value) - Int64(rig.pump.wallClock)) < 70 } == true)
            #expect(state.maxBolusUnits?.value == 25)
        } else {
            // A t:slim's dashboard takes its last bolus from history, and keeps its own clock and limits.
            #expect(state.lastBolus == nil)
            #expect(state.pumpTime == nil)
            #expect(state.maxBolusUnits == nil)
        }
    }

    // MARK: - Missed notices

    /// A Mobi never sends the notice it raised while the link was down, and one raised while up can be lost
    /// too: the bolus status is read again 30 s after the bolus should have ended, so a finished bolus doesn't
    /// stay shown as running until a timed read. A t:slim keeps its timed reads as the only backstop.
    @Test(arguments: TestPump.allCases) func aFinishedBolusIsReadAgainAfterItsExpectedEnd(_ model: TestPump) async {
        var configuration = PumpSession.Configuration()
        // Long timed reads, so only the read after the expected end can see the bolus end.
        configuration.statusInterval = 30 * 60
        configuration.statusIntervalWhileBolusing = 30 * 60
        let rig = await heldRig(model, configuration: configuration)
        rig.pump.startBolus(id: 41, milliunits: 2000)
        // The start's notice arrives; the end's is lost.
        rig.transport.qualifyingEvents(.bolusChange)
        await rig.settle()
        #expect(await rig.session.state.bolusState?.value != .noBolus)
        let ends = rig.pump.deliverySeconds(milliunits: 2000)
        await rig.run(for: ends + 31, step: 1)
        await rig.settle()
        let shown = await rig.session.state.bolusState?.value
        if model == .mobi {
            #expect(shown == .noBolus)
            #expect(await rig.session.state.lastBolus?.value.syncIdentifier == "41")
        } else {
            #expect(shown != .noBolus)
        }
    }

    /// A bolus that ended while the link was down is read as ended on the reconnect, notice or not.
    @Test(arguments: TestPump.allCases) func aBolusThatEndedDuringADropIsReadOnReconnect(_ model: TestPump) async {
        let rig = await heldRig(model, configure: { $0.raisesNotices = true })
        rig.pump.startBolus(id: 42, milliunits: 500)
        await rig.settle()
        #expect(await rig.session.state.bolusState?.value != .noBolus)
        rig.transport.pumpWalksAway()
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 5, step: 1)
        rig.transport.pumpComesBack()
        await rig.untilConnected(limit: 90)
        await rig.settle()
        #expect(await rig.session.state.link == .connected)
        #expect(await rig.session.state.bolusState?.value == .noBolus)
    }

    /// A Mobi's link comes straight back after a drop, as its link policy has it, and the session reads it
    /// whole again on the new connection: the bolus status, the last bolus and the feature bits, since a
    /// notice raised meanwhile is never sent.
    @Test func aMobiReconnectsAtOnceAndIsReadAgain() async {
        let rig = await heldRig(.mobi)
        let reads: [any Message.Type] = [
            CurrentBolusStatusRequest.self, LastBolusStatusV3Request.self, PumpFeaturesV2Request.self,
            CurrentBasalStatusRequest.self, MalfunctionStatusRequest.self
        ]
        let before = reads.map { rig.pump.arrivals(of: $0).count }
        rig.transport.drop()
        await rig.untilConnected(limit: 5)
        #expect(await rig.session.state.link == .connected)
        await rig.run(for: rig.model.holdSeconds, step: 1)
        for (type, was) in zip(reads, before) {
            #expect(rig.pump.arrivals(of: type).count > was, "\(type)")
        }
    }

    // MARK: - Malfunctions

    /// A Mobi reports a malfunction with the same id beside each alarm, alert and reminder: that twin is left
    /// out, and a malfunction of its own shows with Tandem's table, its code and the support number. A t:slim
    /// shows what it reports, as before.
    @Test(arguments: TestPump.allCases) func malfunctionTwinsAreLeftOut(_ model: TestPump) async {
        let rig = await heldRig(model, configure: { $0.raisesNotices = true })
        rig.pump.alarmBitmap = 1 << 5
        rig.pump.reminderBitmap = 1 << 2
        rig.pump.malfunctionBitmap = (1 << 5) | (1 << 2)
        await rig.settle()
        let alerts = await rig.session.state.alerts?.value ?? []
        let malfunctions = alerts.filter(\.isMalfunction)
        if model == .mobi {
            #expect(malfunctions.isEmpty)
            #expect(count(rig, HighestAamRequest.self) == 0)
        } else {
            #expect(Set(malfunctions.map(\.id)) == [5, 2])
        }
        #expect(alerts.contains { $0.kind == .alarm && $0.id == 5 && !$0.isMalfunction })

        // The alarm clears and its read comes back while the malfunctions read before still hold its twin (the
        // re-read held unanswered here): the twin never stands as a malfunction, and the malfunctions are asked
        // for again at once.
        let reads = count(rig, MalfunctionStatusRequest.self)
        rig.pump.raisesNotices = false
        rig.pump.answers[MessageKey(MalfunctionStatusRequest.self)] = .silent
        rig.pump.alarmBitmap = 0
        rig.transport.qualifyingEvents(.alarm)
        await rig.settle()
        if model == .mobi {
            #expect((await rig.session.state.alerts?.value ?? []).allSatisfy { !$0.isMalfunction })
            #expect(count(rig, MalfunctionStatusRequest.self) == reads + 1)
        }
        // The pump cleared the twin with its alarm; its answers come back.
        rig.pump.answers[MessageKey(MalfunctionStatusRequest.self)] = nil
        rig.pump.malfunctionBitmap &= ~(1 << 5)
        await rig.run(for: 70, step: 1)
        rig.pump.raisesNotices = true

        rig.pump.highestAam = (9, 0x1234)
        rig.pump.malfunctionBitmap |= 1 << 9
        await rig.settle()
        let real = (await rig.session.state.alerts?.value ?? []).filter(\.isMalfunction)
        if model == .mobi {
            #expect(real.map(\.id) == [9])
            #expect(real.first?.title == PumpMalfunctionCopy.title)
            // The code is shown in the app, never in the text a notification posts.
            #expect(real.first?.faultCode == "9-0x1234")
            #expect(real.first?.detail.contains("0x1234") == false)
            #expect(real.first?.detail.contains("Motor") == true)
            #expect(real.first?.detail.contains(PumpMalfunctionCopy.supportPhone) == true)
            #expect(count(rig, HighestAamRequest.self) >= 1)
        } else {
            #expect(Set(real.map(\.id)) == [2, 9])
            #expect(count(rig, HighestAamRequest.self) == 0)
        }
    }

    /// A notice lost, or the malfunction read on the wire as an alarm is raised: the malfunction reply brings
    /// the alarm's twin before the alarm's list is read. The twin never stands, not even for a moment: a new bit
    /// no list explains waits until every list has been read after it.
    @Test func aTwinReadBeforeItsAlarmNeverStands() async {
        let rig = await heldRig(.mobi)
        rig.pump.alarmBitmap = 1 << 5
        rig.pump.malfunctionBitmap = 1 << 5
        // Only the malfunction's notice arrives; the alarm's is lost.
        rig.transport.qualifyingEvents(.malfunction)
        await rig.settle()
        let shownMalfunction = await rig.events.contains {
            if case .alertsChanged(let alerts) = $0 { return alerts.contains(where: \.isMalfunction) }
            return false
        }
        #expect(!shownMalfunction)
        #expect(await rig.session.state.alerts?.value.contains { $0.kind == .alarm && $0.id == 5 } == true)
    }

    /// A malfunction of the pump's own still stands once the lists are read, and stands even when a list can't
    /// be read: waiting for the lists never hides it for long.
    @Test func aRealMalfunctionStandsOnceTheListsAreReadOrCantBe() async {
        let rig = await heldRig(.mobi)
        rig.pump.malfunctionBitmap = 1 << 9
        rig.transport.qualifyingEvents(.malfunction)
        await rig.settle()
        #expect(await rig.session.state.alerts?.value.contains { $0.isMalfunction && $0.id == 9 } == true)

        let stuck = await heldRig(.mobi)
        stuck.pump.answers[MessageKey(ReminderStatusRequest.self)] = .error(code: 0, drops: true)
        stuck.pump.malfunctionBitmap = 1 << 9
        stuck.transport.qualifyingEvents(.malfunction)
        await stuck.settle()
        // A Mobi drops the link after the op-77, taking the other list reads with it: the malfunction stands
        // within a request deadline whether or not the link is back.
        await stuck.run(for: 65, step: 1)
        #expect(await stuck.session.state.alerts?.value.contains { $0.isMalfunction && $0.id == 9 } == true)
    }

    /// A malfunction held back for the lists stands within a request deadline when the link drops before any
    /// of them goes out (so no failed read releases it) and doesn't come back: the wait keeps its time across
    /// the drop.
    @Test func aPendingMalfunctionStandsWhileTheLinkIsDown() async {
        let rig = await heldRig(.mobi)
        await rig.session.holdMalfunctionPending(9)
        rig.transport.pumpWalksAway()
        await rig.settle()
        #expect(await rig.session.state.alerts?.value.contains(where: \.isMalfunction) != true)
        await rig.run(for: 65, step: 1)
        #expect(await rig.session.state.link != .connected)
        #expect(await rig.session.state.alerts?.value.contains { $0.isMalfunction && $0.id == 9 } == true)
    }

    /// The malfunction read after a cleared notification isn't asked after every reply when the pump refuses
    /// it: it waits a request deadline after a refusal.
    @Test func aRefusedMalfunctionReadAfterAClearBacksOff() async {
        let rig = await heldRig(.mobi)
        rig.pump.alarmBitmap = 1 << 5
        rig.transport.qualifyingEvents(.alarm)
        await rig.settle()
        rig.pump.answers[MessageKey(MalfunctionStatusRequest.self)] = .error(code: 0, drops: false)
        let before = count(rig, MalfunctionStatusRequest.self)
        rig.pump.alarmBitmap = 0
        rig.transport.qualifyingEvents(.alarm)
        await rig.settle()
        // Plenty of other replies meanwhile.
        for _ in 0..<5 {
            rig.transport.qualifyingEvents([.iobChange, .battery])
            await rig.settle()
        }
        #expect(count(rig, MalfunctionStatusRequest.self) - before == 1)
    }

    // MARK: - Pairing

    /// The step a Mobi advertises reaches the pairing screen with each sighting, and again when it changes.
    @Test func aMobisAdvertisedPairingStepReachesThePairingScreen() async {
        let rig = Rig(model: .mobi, paired: false)
        rig.pump.pairingStep = .onChargingPad
        await rig.start()
        await rig.session.scanForPairing()
        await rig.settle()
        rig.pump.pairingStep = .readyForCode
        await rig.settle()
        let steps = await rig.events.compactMap { e -> PumpPairingStep? in
            if case .pumpFound(_, _, .mobi, _, let step) = e { return step }
            return nil
        }
        #expect(steps == [.onChargingPad, .readyForCode])
        // A t:slim advertises none.
        let tslim = Rig(model: .tslim, paired: false)
        await tslim.start()
        await tslim.session.scanForPairing()
        await tslim.settle()
        let tslimSteps = await tslim.events.compactMap { e -> PumpPairingStep?? in
            if case .pumpFound(_, _, _, _, let step) = e { return step }
            return nil
        }
        #expect(!tslimSteps.isEmpty)
        #expect(tslimSteps.allSatisfy { $0 == nil })
    }

    /// Reconnecting a Mobi after a pairing scan, so it can be told to unpair, says what this connection read: no
    /// bolus, a bolus running (an extended bolus's later part, which only ExtendedBolusStatus names, included), or
    /// nothing read. After `stop()` it reads nothing and opens nothing.
    @Test func aMobiReconnectedToBeToldToUnpairIsReadForABolusFirst() async {
        // Whatever `meanwhile` starts on the pump starts with the link closed, as during the pairing scan.
        func reconnect(_ rig: Rig, meanwhile: () -> Void = {}) async -> PumpSession.ReconnectReading? {
            let session = rig.session
            await session.scanForPairing()
            await rig.settle()
            #expect(await session.state.link != .connected)
            meanwhile()
            return await rig.run(upTo: 40) { await session.reconnectToPairedPump(waitingUpTo: 30) }
        }
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        #expect(await reconnect(rig) == .runsNoBolus)
        #expect(await reconnect(rig) { rig.pump.startBolus(id: 4242, milliunits: 20_000) } == .runsBolus)
        #expect(await rig.session.bolusUnderway, "the read found the bolus")
        await rig.session.stop()
        #expect(await rig.run(upTo: 5) { await rig.session.reconnectToPairedPump(waitingUpTo: 30) } == .notRead)

        let later = Rig(model: .mobi)
        await later.startHeld()
        let found = await reconnect(later) { later.pump.startExtended(id: 4343, milliunits: 3000, seconds: 3600) }
        #expect(found == .runsBolus, "only ExtendedBolusStatus names the later part")
        #expect(await !later.session.bolusUnderway, "which the session's own bolus check doesn't see")
    }

    /// A wrong code: a Mobi drops the link at key confirmation, and the words for a pump with no screen say
    /// the code was wrong.
    @Test func aWrongCodeOnAMobiSaysTheCodeIsWrong() async {
        let rig = Rig(model: .mobi, paired: false)
        await rig.start()
        try? await rig.session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: rig.pump.name, code: "135791")
        await rig.run(for: 60, step: 0.5)
        #expect(await rig.events.contains(.linkFailed(.pairingDropped)))
        #expect(await rig.session.pairing == nil)
        let words = PumpWording(.mobi)
        #expect(words.pairingDropped.lowercased().contains("incorrect pairing code"))
        #expect(PumpWording(.tslimX2).pairingDropped.contains("Pair Device"))
    }

    // MARK: - Support

    /// The session's support is the one its state, and the app's, are made with.
    @Test(arguments: TestPump.allCases) func theSessionsSupportIsItsStates(_ model: TestPump) async {
        let rig = Rig(model: model)
        #expect(rig.session.support == model.support)
        #expect(await rig.session.state.support == model.support)
        #expect(
            PumpSession.linkConfiguration(for: model.support).supportedModels == model.linkConfiguration.supportedModels
        )
        // The app's build connects to both (the owner's decision of 2026-12-16).
        #expect(PumpSession.linkConfiguration(for: .thisBuild).supportedModels == [.tslim, .mobi])
    }
}

extension PumpSession {
    /// A malfunction bit read and held for the lists, as a malfunction reply no list explains leaves it, with
    /// no list read sent yet.
    func holdMalfunctionPending(_ bit: Int) {
        alertLists.malfunctions = [
            PumpAlert(id: bit, kind: .alarm, title: "", isDismissable: false, malfunctionCode: bit)
        ]
        alertLists.pendingMalfunctions = [bit]
        alertLists.listsToReadForPending = Set(PumpAlertKind.allCases)
        pendingMalfunctionsSince = uptime()
    }
}
