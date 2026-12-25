import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The pump's CGM alerts, through the app: offered on a pump with no screen, sent through the policy, and shown as
/// the pump reports them afterwards. A t:slim is offered none.
@MainActor
@Suite struct MobiPumpCGMAlertsAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    /// As a screen opens: the time it counts reads from, once the read it asks for is in.
    func opened(_ phone: Phone, _ model: AppModel) async -> Date {
        let since = model.now
        await phone.driving(model) { await model.refreshPumpCGMAlerts() }
        _ = await phone.until(model) {
            model.pumpCGMGlucoseAlerts(readSince: since) != nil && model.pumpCGMRateAlerts(readSince: since) != nil
                && model.pumpCGMOutOfRangeAlert(readSince: since) != nil
        }
        return since
    }

    @Test func aMobiOffersThemAndReadsAllThree() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.offersPumpCGMAlerts && model.canEditPumpAlerts)
        let since = await opened(phone, model)
        #expect(model.pumpCGMGlucoseAlerts(readSince: since)?.high.thresholdMgdl == 200)
        #expect(model.pumpCGMRateAlerts(readSince: since)?.rise.mgdlPerMinute == 3)
        #expect(model.pumpCGMOutOfRangeAlert(readSince: since) == PumpCGMOutOfRangeAlert(enabled: true, minutes: 20))
    }

    /// What shows after a save is the pump's own read.
    @Test func theLowAlertIsSavedAndItsReadShows() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.saveCGMGlucoseAlert(
                .low, enabled: true, thresholdMgdl: 70, repeatMinutes: 60, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: true, message: PumpCGMAlertsCopy.saved))
        #expect(await phone.until(model) { model.pumpCGMGlucoseAlerts?.low.thresholdMgdl == 70 })
        #expect(model.pumpCGMGlucoseAlerts?.low.repeatMinutes == 60)
    }

    @Test func theFallAlertIsSaved() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.saveCGMRateAlert(.fall, enabled: true, mgdlPerMinute: 2, readSince: since)
        }
        #expect(result.succeeded)
        let wanted = PumpCGMRateAlert(enabled: true, mgdlPerMinute: 2)
        #expect(await phone.until(model) { model.pumpCGMRateAlerts?.fall == wanted })
    }

    @Test func theOutOfRangeAlertIsTurnedOff() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.saveCGMOutOfRangeAlert(
                enabled: false, minutes: 20, confirmedOff: true, readSince: since)
        }
        #expect(result.succeeded)
        #expect(await phone.until(model) { model.pumpCGMOutOfRangeAlert?.enabled == false })
        #expect(phone.mock.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).map(\.cargo) == [[0, 20, 1]])
    }

    /// The only notice that the sensor's readings have stopped goes off only with the user's yes: without it,
    /// nothing is sent, whoever calls.
    @Test func theOutOfRangeAlertIsNotTurnedOffUnasked() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.saveCGMOutOfRangeAlert(
                enabled: false, minutes: 20, confirmedOff: false, readSince: since)
        }
        #expect(
            result == PumpAlertsResult(succeeded: false, message: PumpCGMAlertsCopy.notSentNotConfirmed, sent: false))
        #expect(phone.mock.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).isEmpty)
        // A new wait with the alert left on needs no yes.
        await phone.driving(model) {
            result = await model.saveCGMOutOfRangeAlert(
                enabled: true, minutes: 45, confirmedOff: false, readSince: since)
        }
        #expect(result.succeeded)
    }

    @Test func aRefusedAlertIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.alertWriteStatus = 1 }
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.saveCGMGlucoseAlert(
                .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 0, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpCGMAlertsCopy.notSaved))
        #expect(model.pumpCGMGlucoseAlerts?.high.thresholdMgdl == 200)
    }

    /// A save faBolus holds back itself is never worded as the pump saying no: a second save while one is out says
    /// why nothing went.
    @Test func aSaveNotSentIsSaidApartFromARefusal() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var results: [PumpAlertsResult] = []
        await phone.driving(model) {
            async let first = model.saveCGMGlucoseAlert(
                .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 0, readSince: since)
            async let second = model.saveCGMRateAlert(.rise, enabled: true, mgdlPerMinute: 2, readSince: since)
            results = await [first, second]
        }
        #expect(results.map(\.message).contains(PumpAlertsCopy.notSentHeld))
        #expect(!results.map(\.message).contains(PumpCGMAlertsCopy.notSaved))
        let sent =
            phone.mock.pump.arrivals(of: CgmHighLowAlertRequest.self).count
            + phone.mock.pump.arrivals(of: CgmRiseFallAlertRequest.self).count
        #expect(sent == 1)
    }

    /// An alert that already matches what the pump has sends nothing, and says so.
    @Test func anUnchangedAlertSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.saveCGMGlucoseAlert(
                .high, enabled: true, thresholdMgdl: 200, repeatMinutes: 0, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.notSentUnchanged, sent: false))
        #expect(phone.mock.pump.arrivals(of: CgmHighLowAlertRequest.self).isEmpty)
    }

    /// The alerts the app holds from before the screen opened aren't saved from: a mask worked out from an old
    /// reading could mark the wrong fields, or leave out one the pump has since changed.
    @Test func aReadingFromBeforeTheScreenOpenedSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        let before = await opened(phone, model)
        #expect(model.pumpCGMGlucoseAlerts(readSince: before) != nil)
        await phone.run(model, for: 5)
        let since = model.now
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.saveCGMGlucoseAlert(
                .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 0, readSince: since)
        }
        #expect(result == PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.notSentNotRead, sent: false))
        #expect(phone.mock.pump.arrivals(of: CgmHighLowAlertRequest.self).isEmpty)
    }

    /// A value faBolus doesn't offer is never sent: 90 minutes, a rate of 4, a wait under 20 minutes.
    @Test func valuesOffTheListsSendNothing() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        var results: [PumpAlertsResult] = []
        await phone.driving(model) {
            results.append(
                await model.saveCGMGlucoseAlert(
                    .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 90, readSince: since))
            results.append(await model.saveCGMRateAlert(.rise, enabled: true, mgdlPerMinute: 4, readSince: since))
            results.append(
                await model.saveCGMOutOfRangeAlert(enabled: true, minutes: 10, confirmedOff: false, readSince: since))
        }
        let outOfRange = PumpAlertsResult(succeeded: false, message: PumpAlertsCopy.notSentOutOfRange, sent: false)
        #expect(results.allSatisfy { $0 == outOfRange })
        #expect(phone.mock.pump.arrivals(of: CgmHighLowAlertRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: CgmRiseFallAlertRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).isEmpty)
    }

    @Test func readOnlyStopsThem() async {
        let (phone, model) = await connected(.mobi())
        let since = await opened(phone, model)
        model.settings.phoneReadOnly = true
        var result = PumpAlertsResult(succeeded: true, message: "")
        await phone.driving(model) {
            result = await model.saveCGMOutOfRangeAlert(
                enabled: false, minutes: 20, confirmedOff: true, readSince: since)
        }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersPumpCGMAlerts)
        await phone.driving(model) {
            await model.refreshPumpCGMAlerts()
            _ = await model.saveCGMOutOfRangeAlert(
                enabled: false, minutes: 20, confirmedOff: true, readSince: .distantPast)
            _ = await model.saveCGMGlucoseAlert(
                .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 0, readSince: .distantPast)
        }
        #expect(phone.mock.pump.arrivals(of: CGMOORAlertSettingsRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: CgmHighLowAlertRequest.self).isEmpty)
    }
}
