import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A Mobi's CGM calibrated, its details and its history, through the app: Calibrate offered in Tandem's states and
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

    /// No correction is offered while Control-IQ is on, as Tandem's Mobi app offers none then.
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
        #expect(model.takeBolusPrefill() == .glucose(mgdl: 210))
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
        #expect(flow.prefill(.glucose(mgdl: 210)))
        #expect(flow.glucoseText == "210" && flow.typedGlucose == 210 && flow.mode == .carbs)
        let typed = BolusFlow(model: model)
        typed.glucoseText = "150"
        #expect(!typed.prefill(.glucose(mgdl: 210)))
        #expect(typed.glucoseText == "150")
        // A screen that has followed a reading has the calculator's units filled in: the fingerstick still goes in.
        let followed = BolusFlow(model: model)
        followed.entryChanged()
        #expect(!followed.unitsText.isEmpty && !followed.unitsEdited)
        #expect(followed.prefill(.glucose(mgdl: 180)))
        #expect(followed.typedGlucose == 180)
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
