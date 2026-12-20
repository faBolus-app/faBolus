import Foundation
import Testing
@testable import faBolusCore

/// The pump CGM alert screens' rules: the ranges and choices Tandem's Mobi app offers, and the masks it marks for
/// what changed.
@Suite struct PumpCGMAlertsTests {
    private static let glucose = PumpCGMGlucoseAlerts(
        high: PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 200, repeatMinutes: 0),
        low: PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 80, repeatMinutes: 30))
    private static let rates = PumpCGMRateAlerts(
        rise: PumpCGMRateAlert(enabled: false, mgdlPerMinute: 3),
        fall: PumpCGMRateAlert(enabled: true, mgdlPerMinute: 2))

    private func glucose(
        _ kind: PumpCGMGlucoseAlertKind, _ enabled: Bool, _ mgdl: Int, _ repeatMinutes: Int,
        _ current: PumpCGMGlucoseAlerts? = PumpCGMAlertsTests.glucose
    ) -> PumpCGMGlucoseAlertChange? {
        PumpCGMGlucoseAlertChange(
            kind: kind, enabled: enabled, thresholdMgdl: mgdl, repeatMinutes: repeatMinutes, current: current)
    }

    @Test func theRangesAndChoicesAreTandems() {
        #expect(PumpCGMGlucoseAlertKind.high.thresholdRange == 120...400)
        #expect(PumpCGMGlucoseAlertKind.low.thresholdRange == 60...100)
        #expect(PumpCGMGlucoseAlertKind.high.defaultMgdl == 200 && PumpCGMGlucoseAlertKind.low.defaultMgdl == 80)
        // No 90 minutes: the pump's list has it, Tandem's Mobi app never offers it.
        #expect(PumpCGMAlertRules.repeatChoices == [0, 15, 30, 60, 120, 180, 240, 300])
        #expect(PumpCGMAlertRules.rateChoices == [2, 3])
        #expect(PumpCGMAlertRules.outOfRangeMinutesRange == 20...200)
        // The type bytes Tandem's Mobi app sends.
        #expect(PumpCGMGlucoseAlertKind.allCases.map(\.rawValue) == [0, 1])
        #expect(PumpCGMRateAlertKind.allCases.map(\.rawValue) == [0, 1])
    }

    /// Only what differs from the pump's last report is marked; with nothing read, all three.
    @Test func aGlucoseAlertMarksWhatChanged() {
        #expect(glucose(.high, true, 250, 0)?.changes == 0x02)
        #expect(glucose(.high, false, 200, 60)?.changes == 0x05)
        #expect(glucose(.low, true, 80, 30) == nil, "nothing changed")
        #expect(glucose(.low, true, 70, 15, nil)?.changes == 0x07)
    }

    @Test func aGlucoseAlertStaysInTandemsRangesAndChoices() {
        #expect(glucose(.high, true, 119, 0) == nil)
        #expect(glucose(.high, true, 401, 0) == nil)
        #expect(glucose(.low, true, 59, 30) == nil)
        #expect(glucose(.low, true, 101, 30) == nil)
        #expect(glucose(.high, true, 120, 0) != nil && glucose(.high, true, 400, 0) != nil)
        #expect(glucose(.low, true, 60, 30) != nil && glucose(.low, true, 100, 30) != nil)
        #expect(glucose(.high, true, 200, 90) == nil, "90 minutes isn't offered")
        #expect(glucose(.high, true, 200, 45) == nil)
    }

    /// A level or repeat the pump already holds off Tandem's lists goes back as it is, unmarked, so turning the alert
    /// off doesn't move it.
    @Test func aHeldValueOffTheListGoesBackUnmarked() {
        let held = PumpCGMGlucoseAlerts(
            high: PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 200, repeatMinutes: 90), low: Self.glucose.low)
        let change = glucose(.high, false, 200, 90, held)
        #expect(change?.changes == 0x01 && change?.repeatMinutes == 90)
    }

    /// A 90-minute repeat the pump holds is shown as itself, and kept on a save of another field. Picking an hour
    /// from it is a change, marked; picking an hour when the pump holds an hour isn't.
    @Test func aHeldNinetyMinuteRepeatIsShownAndKept() {
        let held = PumpCGMGlucoseAlerts(
            high: PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 200, repeatMinutes: 90), low: Self.glucose.low)
        #expect(PumpCGMAlertsCopy.repeatText(90) == "1 h 30 min")
        #expect(
            PumpCGMAlertsCopy.glucoseSummary(enabled: true, threshold: "200 mg/dL", repeatMinutes: 90)
                == "200 mg/dL, again after 1 h 30 min")
        let otherField = glucose(.high, true, 250, 90, held)
        #expect(otherField?.repeatMinutes == 90 && otherField?.changes == 0x02)
        let anHour = glucose(.high, true, 200, 60, held)
        #expect(anHour?.repeatMinutes == 60 && anHour?.changes == 0x04)
        #expect(glucose(.high, true, 200, 90, held) == nil, "the held value again is no change")
        let holdsAnHour = PumpCGMGlucoseAlerts(
            high: PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 200, repeatMinutes: 60), low: Self.glucose.low)
        #expect(glucose(.high, true, 250, 60, holdsAnHour)?.changes == 0x02)
    }

    @Test func aRateAlertMarksWhatChangedAndTakesTwoOrThree() {
        func rate(_ kind: PumpCGMRateAlertKind, _ enabled: Bool, _ value: Int, _ current: PumpCGMRateAlerts?)
            -> PumpCGMRateAlertChange?
        {
            PumpCGMRateAlertChange(kind: kind, enabled: enabled, mgdlPerMinute: value, current: current)
        }
        #expect(rate(.rise, true, 3, Self.rates)?.changes == 0x01)
        #expect(rate(.fall, true, 3, Self.rates)?.changes == 0x02)
        #expect(rate(.fall, false, 3, Self.rates)?.changes == 0x03)
        #expect(rate(.fall, true, 2, Self.rates) == nil, "nothing changed")
        #expect(rate(.rise, true, 2, nil)?.changes == 0x03)
        #expect(rate(.rise, true, 1, Self.rates) == nil)
        #expect(rate(.rise, true, 4, Self.rates) == nil)
    }

    @Test func theOutOfRangeAlertMarksWhatChangedAndSaysWhenItTurnsOff() {
        let on = PumpCGMOutOfRangeAlert(enabled: true, minutes: 20)
        #expect(PumpCGMOutOfRangeChange(enabled: true, minutes: 45, current: on)?.changes == 0x02)
        #expect(PumpCGMOutOfRangeChange(enabled: true, minutes: 20, current: on) == nil, "nothing changed")
        #expect(PumpCGMOutOfRangeChange(enabled: true, minutes: 19, current: on) == nil)
        #expect(PumpCGMOutOfRangeChange(enabled: true, minutes: 201, current: on) == nil)
        #expect(PumpCGMOutOfRangeChange(enabled: true, minutes: 200, current: nil)?.changes == 0x03)
        let off = PumpCGMOutOfRangeChange(enabled: false, minutes: 20, current: on)
        #expect(off?.changes == 0x01 && off?.turnsOff == true)
        #expect(PumpCGMOutOfRangeChange(enabled: true, minutes: 30, current: on)?.turnsOff == false)
        // Already off: a new wait doesn't turn it off again.
        let wasOff = PumpCGMOutOfRangeAlert(enabled: false, minutes: 20)
        #expect(PumpCGMOutOfRangeChange(enabled: false, minutes: 30, current: wasOff)?.turnsOff == false)
    }

    /// The screen says the phone's notification for one of these is the pump's alert: a CGM alert the pump raises
    /// reaches the phone under "CGM alerts & errors", and faBolus's own CGM data lost notice never becomes a
    /// notification, so nothing on the phone stands in for an alert turned off here.
    @Test func thePhonesNotificationForTheseIsThePumps() {
        for id in 0..<32 {
            let alert = PumpAlert(id: id, kind: .cgmAlert, title: "t")
            #expect(NotificationRules.category(for: alert) == .pumpCgmAlert, "CGM alert \(id)")
        }
        #expect(!NotificationBroker.Category.cgmDataLoss.deliversAsNotification)
        #expect(NotificationBroker.Category.pumpCgmAlert.deliversAsNotification)
    }

    @Test func theWordsSayTheRepeatAndTheRate() {
        #expect(PumpCGMAlertsCopy.repeatText(0) == PumpCGMAlertsCopy.never)
        #expect(PumpCGMAlertsCopy.repeatText(120) == "2 h")
        #expect(PumpCGMAlertsCopy.glucoseSummary(enabled: false, threshold: "200 mg/dL", repeatMinutes: 0) == "Off")
        #expect(PumpCGMAlertsCopy.rateText(3, unit: .mgdl) == "3 mg/dL a minute")
    }
}
