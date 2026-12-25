import Testing
import faBolusCore

@testable import HueLights

/// What the alert pages say the lights do is what the lights do, whatever is chosen.
@Suite struct HueReachTests {
    @Test func itMatchesWhatTheLightsShow() {
        let low = conditions(alerts: [.urgentLowGlucose])
        let lowAtNight = conditions(alerts: [.urgentLowGlucose], focus: true)
        for on in [true, false] {
            for targets in [[room], []] {
                for style in [true, false] {
                    for day in HueDayMode.allCases {
                        for night in HueNightMode.allCases {
                            for byHand in [true, false] {
                                for focus in [true, false] {
                                    let s = settings {
                                        $0.enabled = on
                                        $0.targets = targets
                                        $0.dayMode = day
                                        $0.nightMode = night
                                        $0.nightByManualSwitch = byHand
                                        $0.nightFollowsFocus = focus
                                        $0.setStyle(HueAlertStyle(enabled: style, color: .red), for: .lowGlucose)
                                    }
                                    let alert = HueLookSource.alert(.lowGlucose)
                                    let withoutFocus = HueLook.decision(s, low).source == alert
                                    let withFocus = HueLook.decision(s, lowAtNight).source == alert
                                    let expected: HueAlertReach =
                                        switch (withoutFocus, withFocus) {
                                        case (true, true): .always
                                        case (true, false): .byDay
                                        case (false, true): .atNight
                                        case (false, false): .never
                                        }
                                    #expect(s.reach(of: .lowGlucose, paired: true) == expected, "\(s)")
                                    #expect(s.reach(of: .lowGlucose, paired: false) == .notSetUp)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Fresh from pairing with a light chosen: nothing by day.
    @Test func aNewSetupLightsAlertsOnlyAtNight() {
        var s = HueSettings()
        s.enabled = true
        #expect(s.reach(of: .lowGlucose, paired: true) == .never)
        s.targets = [room]
        #expect(s.reach(of: .lowGlucose, paired: true) == .atNight)
        // A rate alert is in a group that starts off.
        #expect(s.reach(of: .other, paired: true) == .never)
    }
}
