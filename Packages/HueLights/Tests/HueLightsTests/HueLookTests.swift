import Foundation
import Testing
import faBolusCore

@testable import HueLights

let now = Date(timeIntervalSince1970: 1_800_000_000)
let room = HueTarget(kind: .room, resourceID: "room-1", name: "Bedroom")

func reading(_ mgdl: Int, ago: TimeInterval = 60, outOfRange: GlucoseOutOfRange? = nil) -> Observed<PumpGlucose> {
    Observed(
        PumpGlucose(mgdl: mgdl, trend: nil, outOfRange: outOfRange), measuredAt: now.addingTimeInterval(-ago),
        receivedAt: now.addingTimeInterval(-ago + 5))
}

func pumpAlert(_ kind: PumpAlertKind, _ id: Int, malfunction: Int? = nil) -> AlertCondition {
    .pumpAlert(PumpAlert(id: id, kind: kind, title: "t", malfunctionCode: malfunction))
}

func settings(_ change: (inout HueSettings) -> Void = { _ in }) -> HueSettings {
    var s = HueSettings()
    s.enabled = true
    s.targets = [room]
    s.dayMode = .glucose
    s.dayBrightness = 70
    change(&s)
    return s
}

func conditions(
    _ glucose: Observed<PumpGlucose>? = nil, alerts: [AlertCondition] = [], focus: Bool = false
) -> HueConditions {
    HueConditions(
        status: PhoneStatus(glucose: glucose, freshness: .standard, conditions: alerts, now: now),
        focusAsksForNight: focus)
}

func group(_ condition: AlertCondition) -> HueAlertGroup? { HueAlertGroup.classify(condition, now: now) }

@Suite struct GlucoseModeTests {
    @Test(arguments: [
        (40, HueColor.deepRed), (53, .deepRed), (54, .red), (69, .red), (70, .green), (180, .green), (181, .yellow),
        (250, .yellow), (251, .orange), (400, .orange)
    ])
    func bandColors(mgdl: Int, color: HueColor) {
        #expect(HueLook.decide(settings(), conditions(reading(mgdl))) == .lit(color, brightness: 70))
    }

    @Test func inRangeCanBeWhite() {
        let s = settings { $0.inRangeWhite = true }
        #expect(HueLook.decide(s, conditions(reading(120))) == .lit(.white, brightness: 70))
        // Only the in-range band changes.
        #expect(HueLook.decide(s, conditions(reading(60))) == .lit(.red, brightness: 70))
    }

    @Test func outOfSensorRangeIsTheFarBand() {
        // The pump's LOW and HIGH carry only the sensor's edge as their number.
        #expect(HueLook.decide(settings(), conditions(reading(40, outOfRange: .low))) == .lit(.deepRed, brightness: 70))
        #expect(
            HueLook.decide(settings(), conditions(reading(400, outOfRange: .high))) == .lit(.orange, brightness: 70))
    }

    @Test func staleReadingNeverShowsItsBandColor() {
        // Six minutes is the default stale window; staleness runs from the measurement time.
        let stale = reading(55, ago: 7 * 60)
        #expect(HueLook.decide(settings(), conditions(stale)) == .lit(.white, brightness: 10))
        #expect(HueLook.decide(settings { $0.staleBehavior = .off }, conditions(stale)) == .off)
    }

    @Test func staleIsFromMeasurementNotArrival() {
        // Measured eight minutes ago but received just now: stale.
        let late = Observed(
            PumpGlucose(mgdl: 120, trend: nil), measuredAt: now.addingTimeInterval(-480), receivedAt: now)
        #expect(HueLook.decide(settings(), conditions(late)) == .lit(.white, brightness: 10))
    }

    @Test func readingFromTheFutureIsStale() {
        let ahead = Observed(
            PumpGlucose(mgdl: 120, trend: nil), measuredAt: now.addingTimeInterval(3600),
            receivedAt: now.addingTimeInterval(3600))
        #expect(HueLook.decide(settings(), conditions(ahead)) == .lit(.white, brightness: 10))
    }

    @Test func noReadingFollowsTheStaleChoice() {
        #expect(HueLook.decide(settings(), conditions(nil)) == .lit(.white, brightness: 10))
        #expect(HueLook.decide(settings { $0.staleBehavior = .off }, conditions(nil)) == .off)
    }

    @Test func dimWhiteIsNeverBrighterThanTheDay() {
        let s = settings { $0.dayBrightness = 4 }
        #expect(HueLook.decide(s, conditions(nil)) == .lit(.white, brightness: 4))
    }

    @Test func offOrNoTargetsLetsGo() {
        #expect(HueLook.decide(settings { $0.enabled = false }, conditions(reading(120))) == .release)
        #expect(HueLook.decide(settings { $0.targets = [] }, conditions(reading(120))) == .release)
        #expect(HueLook.decide(settings { $0.dayMode = .off }, conditions(reading(120))) == .release)
    }
}

@Suite struct NightTests {
    @Test func nightAlertsAreFaintest() {
        let s = settings { $0.nightByManualSwitch = true }
        let look = HueLook.decide(s, conditions(reading(120), alerts: [pumpAlert(.cgmAlert, 3)]))
        #expect(look == .lit(.red, brightness: HueLook.faintest))
        // Dark without an alert, whatever the day mode.
        #expect(HueLook.decide(s, conditions(reading(120))) == .release)
    }

    @Test func nightGlucoseIsFaintest() {
        let s = settings {
            $0.nightByManualSwitch = true
            $0.nightMode = .glucose
        }
        #expect(HueLook.decide(s, conditions(reading(200))) == .lit(.yellow, brightness: HueLook.faintest))
        #expect(HueLook.decide(s, conditions(nil)) == .lit(.white, brightness: HueLook.faintest))
    }

    @Test func nightBrightnessCanBeRaised() {
        let s = settings {
            $0.nightByManualSwitch = true
            $0.nightBrightness = 25
        }
        #expect(HueLook.decide(s, conditions(alerts: [pumpAlert(.cgmAlert, 2)])) == .lit(.orange, brightness: 25))
        // Dim white is still dim.
        var glucose = s
        glucose.nightMode = .glucose
        #expect(HueLook.decide(glucose, conditions(nil)) == .lit(.white, brightness: 10))
        #expect(HueSettings().nightBrightness == HueLook.faintest)
    }

    @Test func nightEvenWhenTheDayIsOff() {
        let s = settings {
            $0.dayMode = .off
            $0.nightByManualSwitch = true
        }
        #expect(HueLook.decide(s, conditions(alerts: [pumpAlert(.alarm, 2)])) == .lit(.magenta, brightness: 0))
    }

    @Test func focusTurnsNightOnOnlyWhenFollowed() {
        let alerts = [pumpAlert(.cgmAlert, 2)]
        #expect(
            HueLook.decide(settings(), conditions(reading(300), alerts: alerts, focus: true))
                == .lit(.orange, brightness: 0))
        let ignoring = settings { $0.nightFollowsFocus = false }
        #expect(
            HueLook.decide(ignoring, conditions(reading(300), alerts: alerts, focus: true))
                == .lit(.orange, brightness: 70))
    }
}

@Suite struct AlertModeTests {
    let day = settings { $0.dayMode = .alerts }

    @Test func noAlertLetsGo() {
        #expect(HueLook.decide(day, conditions(reading(50))) == .release)
    }

    @Test func dayAlertsUseTheDayBrightness() {
        #expect(HueLook.decide(day, conditions(alerts: [pumpAlert(.alert, 2)])) == .lit(.blue, brightness: 70))
    }

    @Test func highestPriorityWins() {
        let alerts = [pumpAlert(.alert, 0), pumpAlert(.cgmAlert, 2), pumpAlert(.alarm, 2), pumpAlert(.cgmAlert, 1)]
        #expect(HueLook.decide(day, conditions(alerts: alerts)) == .lit(.red, brightness: 70))
        #expect(HueLook.decide(day, conditions(alerts: Array(alerts.dropLast()))) == .lit(.magenta, brightness: 70))
    }

    @Test func aGroupSwitchedOffIsPassedOver() {
        var s = day
        s.setStyle(HueAlertStyle(enabled: false, color: .red), for: .lowGlucose)
        let alerts = [pumpAlert(.cgmAlert, 1), pumpAlert(.cgmAlert, 2)]
        #expect(HueLook.decide(s, conditions(alerts: alerts)) == .lit(.orange, brightness: 70))
        #expect(HueLook.decide(s, conditions(alerts: [pumpAlert(.cgmAlert, 1)])) == .release)
    }

    @Test func colorsCanBeChanged() {
        var s = day
        s.setStyle(HueAlertStyle(enabled: true, color: .cyan), for: .highGlucose)
        #expect(HueLook.decide(s, conditions(alerts: [pumpAlert(.cgmAlert, 2)])) == .lit(.cyan, brightness: 70))
    }

    @Test func notificationSwitchesDontMatter() {
        // The lights read the conditions the alert engine tracks; there's no notification category here to
        // be off. A long-unreachable pump lights purple even if its notification is set to never.
        let down = AlertCondition.pumpUnreachable(since: now.addingTimeInterval(-3600))
        #expect(HueLook.decide(day, conditions(alerts: [down])) == .lit(.purple, brightness: 70))
        let brief = AlertCondition.pumpUnreachable(since: now.addingTimeInterval(-60))
        #expect(HueLook.decide(day, conditions(alerts: [brief])) == .release)
    }

    @Test func aPumpAlertGoesStaleWhileThePumpIsOutOfReach() {
        let high = pumpAlert(.cgmAlert, 2)
        let window = FreshnessThresholds.standard.pumpStatusStaleAfter
        let recent = AlertCondition.pumpUnreachable(since: now.addingTimeInterval(-window + 60))
        #expect(HueLook.decide(day, conditions(alerts: [high, recent])) == .lit(.orange, brightness: 70))
        // Past the window the pump's last alerts are stale: only "pump out of reach" shows.
        let long = AlertCondition.pumpUnreachable(since: now.addingTimeInterval(-3600))
        #expect(HueLook.decide(day, conditions(alerts: [high, long])) == .lit(.purple, brightness: 70))
        // Conditions the phone judges itself still count.
        #expect(HueLook.decide(day, conditions(alerts: [high, long, .urgentLowGlucose])) == .lit(.red, brightness: 70))
    }

    @Test func otherAlertsAreOffByDefault() {
        let reminder = pumpAlert(.reminder, 3)
        #expect(HueLook.decide(day, conditions(alerts: [reminder])) == .release)
        var s = day
        s.setStyle(HueAlertStyle(enabled: true, color: .cyan), for: .other)
        #expect(HueLook.decide(s, conditions(alerts: [reminder])) == .lit(.cyan, brightness: 70))
    }

    /// What the bedtime check found lights the lamps (yellow, on by default), below every alert but the rest,
    /// and at night brightness under a Focus asking for night.
    @Test func theBedtimeCheckLightsTheLamps() {
        #expect(HueLook.decide(day, conditions(alerts: [.bedtimeCheck])) == .lit(.yellow, brightness: 70))
        #expect(
            HueLook.decide(day, conditions(alerts: [.bedtimeCheck, .bolusResultUnknown]))
                == .lit(.purple, brightness: 70))
        #expect(
            HueLook.decide(day, conditions(alerts: [.bedtimeCheck, pumpAlert(.reminder, 1)]))
                == .lit(.yellow, brightness: 70))
        // Night (a Focus asking for it, night mode on alerts by default): the faintest level.
        #expect(HueLook.decide(day, conditions(alerts: [.bedtimeCheck], focus: true)) == .lit(.yellow, brightness: 0))
    }
}

@Suite struct ClassificationTests {
    @Test func groups() {
        #expect(group(pumpAlert(.cgmAlert, 1)) == .lowGlucose)
        #expect(group(pumpAlert(.cgmAlert, 3)) == .lowGlucose)
        #expect(group(pumpAlert(.alert, 51)) == .lowGlucose)
        #expect(group(.urgentLowGlucose) == .lowGlucose)
        #expect(group(pumpAlert(.alarm, 2)) == .pumpAlarm)
        #expect(group(pumpAlert(.alarm, 99)) == .pumpAlarm)
        #expect(group(pumpAlert(.cgmAlert, 2)) == .highGlucose)
        #expect(group(pumpAlert(.alert, 50)) == .highGlucose)
        for id in [0, 2, 3, 17] { #expect(group(pumpAlert(.alert, id)) == .pumpSupplies) }
        #expect(group(.bolusResultUnknown) == .appAlert)
        #expect(group(.bolusRecordUnreadable) == .appAlert)
        #expect(group(pumpAlert(.cgmAlert, 5)) == .other)
        #expect(group(pumpAlert(.reminder, 1)) == .other)
        #expect(group(.pumpConnectionUnstable) == .other)
        #expect(group(.cgmDataLoss) == .other)
        #expect(group(.bedtimeCheck) == .bedtimeCheck)
    }


    @Test func ids() {
        // An id means something only within its kind: a reminder or CGM alert with an alert's id is not it.
        #expect(group(pumpAlert(.reminder, 0)) == .other)
        #expect(group(pumpAlert(.cgmAlert, 51)) == .other)
        #expect(group(pumpAlert(.alert, 1)) == .other)
    }

    @Test func malfunctionIsAnAlarm() {
        #expect(group(pumpAlert(.alarm, 3, malfunction: 3)) == .pumpAlarm)
    }

    @Test func anUnreachablePumpLightsOnlyAfterTheDelay() {
        let delay = HueAlertGroup.pumpUnreachableAfter
        #expect(group(.pumpUnreachable(since: now.addingTimeInterval(-delay + 1))) == nil)
        #expect(group(.pumpUnreachable(since: now.addingTimeInterval(-delay))) == .appAlert)
        // A time ahead of the phone's clock hasn't waited at all.
        #expect(group(.pumpUnreachable(since: now.addingTimeInterval(600))) == nil)
    }
}

@Suite struct SettingsCodingTests {
    @Test func roundTrips() throws {
        var s = settings { $0.nightMode = .glucose }
        s.setStyle(HueAlertStyle(enabled: false, color: .white), for: .appAlert)
        let back = try JSONDecoder().decode(HueSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func aBadFieldKeepsTheOthers() throws {
        let json = #"{"enabled":true,"dayMode":"disco","dayBrightness":500,"nightBrightness":-4,"inRangeWhite":true}"#
        let s = try JSONDecoder().decode(HueSettings.self, from: Data(json.utf8))
        #expect(s.enabled && s.inRangeWhite)
        #expect(s.dayMode == .off)
        #expect(s.dayBrightness == 100)
        #expect(s.nightBrightness == 0)
        // Saved before night brightness existed: the faintest.
        let old = try JSONDecoder().decode(HueSettings.self, from: Data(#"{"enabled":true}"#.utf8))
        #expect(old.nightBrightness == 0)
    }
}

@Suite struct ColorTests {
    @Test func srgbPrimariesLandOnTheirChromaticities() {
        let white = CIEPoint.fromSRGB(red: 1, green: 1, blue: 1)
        #expect(abs(white.x - 0.3127) < 0.001 && abs(white.y - 0.3290) < 0.001)
        let red = CIEPoint.fromSRGB(red: 1, green: 0, blue: 0)
        #expect(abs(red.x - 0.64) < 0.001 && abs(red.y - 0.33) < 0.001)
        let green = CIEPoint.fromSRGB(red: 0, green: 1, blue: 0)
        #expect(abs(green.x - 0.30) < 0.001 && abs(green.y - 0.60) < 0.001)
    }

    @Test func everyColorIsDistinct() {
        let points = Set(HueColor.allCases.map { "\(($0.xy.x * 1000).rounded()),\(($0.xy.y * 1000).rounded())" })
        #expect(points.count == HueColor.allCases.count)
    }
}
