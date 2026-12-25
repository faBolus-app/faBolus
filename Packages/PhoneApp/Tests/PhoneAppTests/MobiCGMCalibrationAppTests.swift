import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A Mobi's CGM calibrated, its details and its history, through the app: Calibrate offered in the right states and
/// sent through the policy, worded from the pump's answer and the read after it, then a low notice or a correction
/// offer whose Yes only opens the bolus screen with the fingerstick. A t:slim is offered none of it.
@MainActor
@Suite struct MobiCGMCalibrationAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        let pump = phone.mock.pump
        pump.cgmSessionState = 2
        pump.cgmSensorType = 3
        pump.cgmSensorStartedAt = pump.wallClockAtStart &- 3 * 86_400
        configure(pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    func calibrate(_ phone: Phone, _ model: AppModel, _ mgdl: Int) async -> CGMCalibrationResult? {
        var result: CGMCalibrationResult?
        await phone.driving(model) { result = await model.calibrateCGM(mgdl: mgdl) }
        return result
    }

    @Test func aCalibrationIsSentAndWordedFromTheReadAfter() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.canCalibrateCGM)
        let result = await calibrate(phone, model, 140)
        #expect(result?.succeeded == true)
        #expect(result?.message == CGMCalibrationCopy.taken(140, unit: .mgdl, lastCalibration: "just now"))
        #expect(phone.mock.pump.calibrations == [140])
    }

    /// Under 70 mg/dL the pump's answer is followed by a low notice, never an offer.
    @Test func aLowFingerstickGetsANotice() async {
        let (phone, model) = await connected(.mobi())
        #expect(await calibrate(phone, model, 60)?.followUp == .lowNotice)
    }

    /// No correction is offered while Control-IQ is on.
    @Test func noCorrectionWhileControlIQIsOn() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQEnabled = true }
        let result = await calibrate(phone, model, 300)
        #expect(result?.succeeded == true && result?.followUp == nil)
    }

    /// A refusal or no answer is never shown as done, and nothing follows it.
    @Test func theWordsFollowTheAnswer() {
        let refused = AppModel.calibrationResult(140, CGMCalibrationWrite(outcome: .refused), unit: .mgdl)
        #expect(refused == CGMCalibrationResult(succeeded: false, message: CGMCalibrationCopy.refused))
        let unconfirmed = AppModel.calibrationResult(140, CGMCalibrationWrite(outcome: .unconfirmed), unit: .mgdl)
        #expect(unconfirmed == CGMCalibrationResult(succeeded: false, message: CGMCalibrationCopy.unconfirmed))
        let held = AppModel.calibrationResult(140, CGMCalibrationWrite(outcome: .notSent), unit: .mgdl)
        #expect(held == CGMCalibrationResult(succeeded: false, message: CGMCalibrationCopy.notSentBusy))
        let taken = AppModel.calibrationResult(
            140, CGMCalibrationWrite(outcome: .accepted), unit: .mgdl, followUp: .lowNotice)
        #expect(taken.message == CGMCalibrationCopy.taken(140, unit: .mgdl, lastCalibration: nil))
        #expect(taken.followUp == .lowNotice)
    }

    /// Yes opens the bolus screen with the fingerstick as its glucose, taken once while the offer is open; it sends
    /// nothing. A closed offer opens nothing.
    @Test func theOfferOnlyOpensTheBolusScreen() async {
        let (phone, model) = await connected(.mobi())
        let before = phone.mock.pump.arrivals.count
        let open = CalibrationCorrectionOffer(bgMgdl: 210, insulinOnBoardUnits: 0.5, expiresAt: model.now + 180)
        #expect(model.openBolusForCalibration(open))
        #expect(model.openBolusRequested)
        #expect(model.takeBolusPrefill() == .glucose(mgdl: 210, measuredAt: model.now))
        #expect(model.takeBolusPrefill() == nil)
        model.openBolusRequested = false
        let closed = CalibrationCorrectionOffer(bgMgdl: 210, insulinOnBoardUnits: 0.5, expiresAt: model.now)
        #expect(!model.openBolusForCalibration(closed))
        #expect(!model.openBolusRequested && model.bolusPrefill == nil)
        #expect(phone.mock.pump.arrivals.count == before)
    }

    /// The bolus screen takes the fingerstick as a typed glucose, into an empty field only.
    @Test func theBolusScreenTakesTheFingerstickAsTyped() async {
        let (_, model) = await connected(.mobi())
        let flow = BolusFlow(model: model)
        #expect(flow.prefill(.glucose(mgdl: 210, measuredAt: model.now)))
        #expect(flow.glucoseText == "210" && flow.typedGlucose == 210 && flow.mode == .carbs)
        let typed = BolusFlow(model: model)
        typed.glucoseText = "150"
        #expect(!typed.prefill(.glucose(mgdl: 210, measuredAt: model.now)))
        #expect(typed.glucoseText == "150")
        // A screen that has followed a reading has the calculator's units filled in: the fingerstick still goes in.
        let followed = BolusFlow(model: model)
        followed.entryChanged()
        #expect(!followed.unitsText.isEmpty && !followed.unitsEdited)
        #expect(followed.prefill(.glucose(mgdl: 180, measuredAt: model.now)))
        #expect(followed.typedGlucose == 180)
    }

    /// The fingerstick faBolus filled in counts as long as a CGM reading does, from when it was entered: after that it
    /// is cleared, said so, and the dose follows the CGM reading, never a correction from a glucose of long ago.
    @Test func anOldFingerstickIsClearedAndCorrectsNothing() async {
        let (phone, model) = await connected(.mobi())
        let flow = BolusFlow(model: model)
        #expect(flow.prefill(.glucose(mgdl: 300, measuredAt: model.now)))
        #expect(flow.fingerstickCountsUntil == model.now + model.freshness.glucoseStaleAfter)
        #expect(!flow.clearOldFingerstick() && flow.typedGlucose == 300)
        await phone.run(model, for: model.freshness.glucoseStaleAfter + 1, step: 5)
        // Confirm comes first here: it sizes nothing from the old one, and the user sees the dose without it.
        await phone.driving(model) { await flow.confirm() }
        #expect(flow.phase == .editing && flow.glucoseText.isEmpty)
        #expect(flow.oldFingerstickNote == BolusFlow.oldFingerstickText)
        #expect(flow.glucoseForCalculation == flow.currentReading)
        flow.glucoseText = "150"
        #expect(flow.oldFingerstickNote == nil)
        // Nor does one already too old go in.
        let late = BolusFlow(model: model)
        #expect(!late.prefill(.glucose(mgdl: 300, measuredAt: model.now - model.freshness.glucoseStaleAfter - 1)))
        await model.shutdown()
    }

    /// One the user has edited is their own, and stays.
    @Test func anEditedFingerstickStays() async {
        let (phone, model) = await connected(.mobi())
        let flow = BolusFlow(model: model)
        #expect(flow.prefill(.glucose(mgdl: 300, measuredAt: model.now)))
        flow.glucoseText = "301"
        #expect(flow.fingerstickCountsUntil == nil)
        await phone.run(model, for: model.freshness.glucoseStaleAfter + 1, step: 5)
        #expect(!flow.clearOldFingerstick() && flow.typedGlucose == 301)
        await model.shutdown()
    }

    /// With everything the pump reports current and a high fingerstick, the offer comes: every input it needs is one a
    /// Mobi's reads bring.
    @Test func aHighFingerstickIsOfferedACorrection() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQEnabled = false }
        #expect(await phone.until(model) { model.startUpCalibrationAsked == false })
        guard case .correctionOffer(let offer)? = await calibrate(phone, model, 350)?.followUp else {
            Issue.record("a correction must be offered: \(model.calibrationInputs(350, startUpCalibration: false))")
            return
        }
        #expect(offer.bgMgdl == 350 && offer.isOpen(now: model.now))
        await model.shutdown()
    }

    /// The sensor's own request for a start-up calibration is judged before the fingerstick goes: the pump may clear it
    /// as it takes this one, and nothing is offered after a start-up calibration.
    @Test func aStartUpCalibrationIsJudgedBeforeItGoes() async {
        let (phone, model) = await connected(.mobi()) {
            $0.controlIQEnabled = false
            $0.cgmAlertBitmap = 1 << 16
        }
        #expect(await phone.until(model) { model.startUpCalibrationAsked == true })
        // Slow enough for the pump's cleared alert to be read before the write ends.
        phone.mock.pump.answers[MessageKey(TimeSinceResetRequest.self)] = .late(seconds: 5)
        var result: CGMCalibrationResult?
        Task { @MainActor in result = await model.calibrateCGM(mgdl: 350) }
        await phone.settle(model)
        phone.mock.pump.cgmAlertBitmap = 0
        phone.mock.transport.qualifyingEvents(.cgmAlert)
        #expect(await phone.until(model) { model.startUpCalibrationAsked == false })
        #expect(await phone.until(model) { result != nil })
        #expect(result?.succeeded == true && result?.followUp == nil)
        await model.shutdown()
    }

    /// No session running: not offered, and nothing sent.
    @Test func notOfferedWithoutASessionRunning() async {
        let (phone, model) = await connected(.mobi()) { $0.cgmSessionState = 0 }
        #expect(!model.canCalibrateCGM)
        #expect(await calibrate(phone, model, 140)?.message == CGMCalibrationCopy.notSentBusy)
        #expect(phone.mock.pump.bgEntries.isEmpty)
    }

    /// A pending start counts as running, as for Stop: offered once out of warm-up (status C here), and worded as
    /// starting in the details. A stop pending counts as stopped: not offered.
    @Test func aPendingStartIsOfferedAndAStopPendingIsnt() async {
        let (phone, model) = await connected(.mobi()) {
            $0.cgmSessionState = 1
            $0.dynamicCGMWarmUp = true
            $0.cgmWarmUpSecondsLeft = 0
        }
        #expect(model.pumpCGMSession == true)
        // Not from status B, which says nothing of a pending start's warm-up; status C comes with a later routine read.
        #expect(!model.canCalibrateCGM)
        await phone.run(model, for: 11 * 60, step: 5)
        #expect(model.pump.cgmSession?.value.warmUpSecondsRemaining == 0)
        #expect(model.canCalibrateCGM)
        #expect(model.cgmInfoRows.contains(CGMInfoRow(label: CGMInfoCopy.session, value: "Starting")))
        #expect(await calibrate(phone, model, 140)?.succeeded == true)
        let (_, stopping) = await connected(.mobi()) { $0.cgmSessionState = 3 }
        #expect(stopping.pumpCGMSession == false)
        #expect(!stopping.canCalibrateCGM)
    }

    @Test func aBGOutsideTheRangeIsRefusedFirst() async {
        let (phone, model) = await connected(.mobi())
        #expect(await calibrate(phone, model, 601)?.message == CGMCalibrationCopy.invalid(unit: .mgdl))
        #expect(phone.mock.pump.bgEntries.isEmpty)
    }

    @Test func readOnlyStopsIt() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        #expect(await calibrate(phone, model, 140)?.succeeded == false)
        #expect(phone.mock.pump.bgEntries.isEmpty)
    }

    /// The details are what the pump reported: the sensor and its session, here a running G7.
    @Test func theDetailsAreThePumps() async {
        let (_, model) = await connected(.mobi())
        let rows = model.cgmInfoRows
        #expect(rows.first == CGMInfoRow(label: CGMInfoCopy.sensor, value: "Dexcom G7"))
        #expect(rows.contains(CGMInfoRow(label: CGMInfoCopy.session, value: "Running")))
        #expect(!rows.contains { $0.label == CGMInfoCopy.transmitterID })
    }

    /// With the pump out of reach for long, the session is shown with its age, never as running now.
    @Test func anOldSessionIsShownWithItsAge() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.transport.pumpWalksAway()
        await phone.run(model, for: 2 * 3600, step: 120)
        #expect(model.cgmInfoRows.contains(CGMInfoRow(label: CGMInfoCopy.session, value: "Running, 2 h ago")))
        await model.shutdown()
    }

    /// The history is the logbook's CGM events, nothing else.
    @Test func theHistoryIsTheLogbooksCGMEvents() async {
        let (_, model) = await connected(.mobi())
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        model.logbook = [
            HistoryEvent(id: 3, date: at, category: .cgmCalibration, title: "CGM calibrated"),
            HistoryEvent(id: 2, date: at, category: .bolus, title: "Bolus delivered"),
            HistoryEvent(id: 1, date: at, category: .cgmAlert, title: "CGM alert")
        ]
        #expect(model.cgmHistory.map(\.id) == [3, 1])
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.canCalibrateCGM)
        #expect(model.cgmInfoRows.isEmpty)
        model.logbook = [HistoryEvent(id: 1, date: model.now, category: .cgmAlert, title: "CGM alert")]
        #expect(model.cgmHistory.isEmpty)
        _ = await calibrate(phone, model, 140)
        #expect(phone.mock.pump.bgEntries.isEmpty)
    }
}
