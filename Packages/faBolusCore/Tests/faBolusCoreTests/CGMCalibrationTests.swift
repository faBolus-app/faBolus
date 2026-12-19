import Foundation
import Testing
@testable import faBolusCore

/// Calibrate CGM's rules, following Tandem's Mobi app: when it is offered, and what may follow a calibration the
/// pump took.
@Suite struct CGMCalibrationTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func session(_ state: PumpCGMSession.State?, warmUp: Int? = nil, readAgo: TimeInterval = 60)
        -> Observed<PumpCGMSession>
    {
        let read = now.addingTimeInterval(-readAgo)
        return Observed(
            PumpCGMSession(
                sensor: .g7, secondsRemaining: 0, durationSeconds: 0, gracePeriod: false, transmitterBattery: nil,
                state: state, warmUpSecondsRemaining: warmUp),
            measuredAt: read, receivedAt: read)
    }

    let started = Date(timeIntervalSince1970: 1_800_000_000 - 86_400)
    var reading: Date { now.addingTimeInterval(-300) }

    func offered(_ session: Observed<PumpCGMSession>?, connected: Bool = true) -> Bool {
        CGMCalibration.isOffered(
            connected: connected, session: session, sensorStarted: started, lastReading: reading, now: now)
    }

    func warmedUp(_ session: Observed<PumpCGMSession>, started: Date?, reading: Date?) -> Bool {
        CGMCalibration.outOfWarmUp(session: session, sensorStarted: started, lastReading: reading, now: now)
    }

    /// Active or a pending start, connected, out of warm-up: offered. Stopped, a stop pending, a state not known or
    /// not read, or not connected: not.
    @Test func itIsOfferedInTandemsStates() {
        for state in [PumpCGMSession.State.active, .startPending] {
            #expect(offered(session(state)), "\(state)")
            #expect(!offered(session(state), connected: false), "\(state)")
        }
        for state in [PumpCGMSession.State.stopped, .stopPending, .unknown(7)] {
            #expect(!offered(session(state)), "\(state)")
        }
        #expect(!offered(session(nil)))
        #expect(!offered(nil))
    }

    /// Status C's warm-up counts down from its read; with status B a reading since the sensor started ends it, and
    /// none, or no start time, keeps it.
    @Test func theWarmUpDecides() {
        #expect(!warmedUp(session(.active, warmUp: 600), started: started, reading: reading))
        #expect(warmedUp(session(.active, warmUp: 600, readAgo: 601), started: nil, reading: nil))
        #expect(warmedUp(session(.active, warmUp: 0), started: nil, reading: nil))
        #expect(warmedUp(session(.active), started: started, reading: reading))
        #expect(!warmedUp(session(.active), started: reading, reading: started))
        #expect(!warmedUp(session(.active), started: nil, reading: reading))
        #expect(!warmedUp(session(.active), started: started, reading: nil))
    }

    @Test func aPendingStartIsRunningAndAStopPendingIsnt() {
        #expect(PumpCGMSession.State(id: 1).isRunning == true)
        #expect(PumpCGMSession.State(id: 2).isRunning == true)
        #expect(PumpCGMSession.State(id: 0).isRunning == false)
        #expect(PumpCGMSession.State(id: 3).isRunning == false)
        #expect(PumpCGMSession.State(id: 4).isRunning == nil)
    }

    /// Every input known and favourable: 200 mg/dL, target 110, factor 30, 1 U on board, a 2 U correction.
    func inputs(
        bg: Int = 200, target: Int? = 110, factor: Int? = 30, iob: Double? = 1, controlIQ: Bool? = false,
        bolus: Bool? = false, delivering: Bool? = true, startUp: Bool? = false
    ) -> CGMCalibration.FollowUpInputs {
        CGMCalibration.FollowUpInputs(
            bgMgdl: bg, targetMgdl: target, correctionFactor: factor, insulinOnBoardUnits: iob, controlIQOn: controlIQ,
            bolusRunning: bolus, deliveringInsulin: delivering, startUpCalibration: startUp)
    }

    @Test func aCorrectionIsOfferedForThreeMinutes() throws {
        let followUp = CGMCalibration.followUp(inputs(), now: now)
        guard case .correctionOffer(let offer)? = followUp else {
            Issue.record("expected an offer, got \(String(describing: followUp))")
            return
        }
        #expect(offer.bgMgdl == 200 && offer.insulinOnBoardUnits == 1)
        #expect(offer.expiresAt == now.addingTimeInterval(180))
        #expect(offer.isOpen(now: now.addingTimeInterval(179)))
        #expect(!offer.isOpen(now: now.addingTimeInterval(180)))
    }

    /// Each of Tandem's conditions, failed or not known, offers nothing.
    @Test func eachConditionHoldsTheOfferBack() {
        let held: [CGMCalibration.FollowUpInputs] = [
            inputs(bg: 110), inputs(bg: 100), inputs(target: nil), inputs(factor: nil), inputs(factor: 0),
            inputs(iob: nil), inputs(iob: 3), inputs(controlIQ: true), inputs(controlIQ: nil), inputs(bolus: true),
            inputs(bolus: nil), inputs(delivering: false), inputs(delivering: nil), inputs(startUp: true),
            inputs(startUp: nil)
        ]
        for input in held {
            #expect(CGMCalibration.followUp(input, now: now) == nil, "\(input)")
        }
        // Exactly the active insulin the correction would give: (200 − 110) / 30 = 3 U, nothing left.
        #expect(CGMCalibration.followUp(inputs(iob: 2.99), now: now) != nil)
    }

    /// Under 70 mg/dL: a low notice whatever else holds, but none after the start-up calibration.
    @Test func aLowBGGetsANotice() {
        #expect(CGMCalibration.followUp(inputs(bg: 69, controlIQ: true, bolus: nil), now: now) == .lowNotice)
        #expect(CGMCalibration.followUp(inputs(bg: 69, startUp: nil), now: now) == .lowNotice)
        #expect(CGMCalibration.followUp(inputs(bg: 69, startUp: true), now: now) == nil)
        #expect(CGMCalibration.followUp(inputs(bg: 70, target: 120), now: now) == nil)
    }

    /// The start-up calibration is the pump's CGM alert 16 or 17; unread alerts say nothing.
    @Test func theStartUpCalibrationComesFromThePumpsAlerts() {
        func alert(_ id: Int, _ kind: PumpAlertKind) -> PumpAlert {
            PumpAlert(id: id, kind: kind, title: "", detail: "", isDismissable: true)
        }
        #expect(CGMCalibration.startUpCalibration(in: nil) == nil)
        #expect(CGMCalibration.startUpCalibration(in: []) == false)
        #expect(CGMCalibration.startUpCalibration(in: [alert(16, .cgmAlert)]) == true)
        #expect(CGMCalibration.startUpCalibration(in: [alert(17, .cgmAlert)]) == true)
        #expect(CGMCalibration.startUpCalibration(in: [alert(16, .alert), alert(4, .cgmAlert)]) == false)
    }

    @Test func theRangeIsATypedBGs() {
        #expect(CGMCalibration.isValid(mgdl: 20) && CGMCalibration.isValid(mgdl: 600))
        #expect(!CGMCalibration.isValid(mgdl: 19) && !CGMCalibration.isValid(mgdl: 601))
    }

    @Test func theWordsUseTheUsersUnitAndThePumpsTime() {
        #expect(CGMCalibrationCopy.confirmTitle(123, unit: .mgdl) == "Calibrate with 123 mg/dL?")
        #expect(
            CGMCalibrationCopy.taken(123, unit: .mgdl, lastCalibration: "just now")
                == "The pump took 123 mg/dL as a calibration. It reports the last calibration just now.")
        #expect(CGMCalibrationCopy.taken(123, unit: .mgdl, lastCalibration: nil).hasSuffix("as a calibration."))
        #expect(CGMCalibrationCopy.invalid(unit: .mgdl) == "Enter a BG from 20 to 600 mg/dL.")
    }
}

/// The CGM history's categories: the logbook keeps showing a CGM alert with the pump's alerts and leaves sessions
/// and calibrations to the CGM history.
@Suite struct CGMHistoryCategoryTests {
    @Test func theLogbookShowsWhatItShowedBefore() {
        #expect(HistoryEvent.Category.cgmAlert.logbookCategory == .alert)
        #expect(HistoryEvent.Category.cgmSession.logbookCategory == nil)
        #expect(HistoryEvent.Category.cgmCalibration.logbookCategory == nil)
        #expect(HistoryEvent.Category.bolus.logbookCategory == .bolus)
        #expect(
            HistoryEvent.Category.logbookCases
                == HistoryEvent.Category.allCases.filter { !HistoryEvent.Category.cgmCases.contains($0) })
        #expect(HistoryEvent.Category.cgmAlert.symbol == HistoryEvent.Category.alert.symbol)
    }
}
