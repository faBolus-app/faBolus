import Foundation
import Testing

@testable import faBolusCore

/// The pump's glucose and sensor alerts, each with a phone switch of its own, and the pump whose alerts have none.
struct PumpAlertSwitchTests {
    private typealias Broker = NotificationBroker

    private static func alert(_ kind: PumpAlertKind, _ id: Int) -> PumpAlert {
        PumpAlert(id: id, kind: kind, title: "Test")
    }

    private static func delivers(
        _ alert: PumpAlert, _ policy: AlertPolicy, ceiling: AlertEscalation = .none
    ) -> Bool {
        Broker.decide(
            NotificationRules.category(for: alert), policy: policy, ceiling: ceiling, alert: PumpAlertSwitch(alert)
        ).deliver
    }

    @Test func eachAlertHasTheSwitchOfWhatItWarnsOf() {
        let expected: [(PumpAlertKind, Int, PumpAlertSwitch?)] = [
            (.alert, 51, .controlIQLow), (.cgmAlert, 1, .fixedLow), (.cgmAlert, 3, .lowGlucose),
            (.cgmAlert, 7, .falling), (.cgmAlert, 8, .falling), (.alert, 50, .controlIQHigh),
            (.cgmAlert, 2, .highGlucose), (.cgmAlert, 5, .rising), (.cgmAlert, 6, .rising),
            (.cgmAlert, 14, .sensor), (.alert, 48, .sensor),
            // An alarm on the same number is the pump's, never a glucose alert.
            (.alarm, 2, nil), (.alarm, 51, nil), (.reminder, 3, nil), (.alert, 0, nil)
        ]
        for (kind, id, alert) in expected {
            #expect(PumpAlertSwitch(Self.alert(kind, id)) == alert, "\(kind) \(id)")
        }
        let lows = Set(PumpAlertSwitch.allCases.filter { $0.topic == .low })
        #expect(lows == [.controlIQLow, .lowGlucose, .fixedLow, .falling])
    }

    /// An update changes nothing by itself: a setting saved before these switches covers what it covered.
    @Test func aSavedSettingKeepsWhatItCovered() throws {
        let json = #"{"off":["pumpCgmAlert"]}"#.data(using: .utf8)!
        let policy = try JSONDecoder().decode(AlertPolicy.self, from: json)
        for alert in PumpAlertSwitch.allCases {
            #expect(policy.isOn(alert) == (alert.category == .pumpAlert), "\(alert.rawValue)")
        }
        #expect(!Self.delivers(Self.alert(.cgmAlert, 3), policy))
        #expect(Self.delivers(Self.alert(.alert, 51), policy))
    }

    @Test func oneSwitchMovesOneAlert() throws {
        var policy = AlertPolicy()
        policy.setOn(false, for: .highGlucose)
        #expect(!Self.delivers(Self.alert(.cgmAlert, 2), policy))
        #expect(Self.delivers(Self.alert(.cgmAlert, 3), policy) && Self.delivers(Self.alert(.cgmAlert, 1), policy))
        let again = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(policy))
        #expect(again == policy)
    }

    /// "Pump problems" off leaves the Control-IQ alerts, on the pages for lows and highs, as they were.
    @Test func pumpProblemsDoesNotMoveTheControlIQAlerts() {
        var policy = AlertPolicy()
        policy.setOn(false, for: .controlIQHigh)
        policy.setOn(false, for: Broker.Category.pumpAlert)
        #expect(policy.isOn(.controlIQLow) && !policy.isOn(.controlIQHigh))
        #expect(!Self.delivers(Self.alert(.alert, 0), policy) && Self.delivers(Self.alert(.alert, 51), policy))
        policy.setOn(true, for: Broker.Category.pumpAlert)
        #expect(!policy.isOn(.controlIQHigh))
    }

    /// A pump with no screen can only be cleared from the phone, so no setting hides its alerts. faBolus's own still
    /// follow theirs.
    @Test func noSettingHidesAnAlertOnlyThePhoneCanClear() {
        var policy = AlertPolicy()
        policy.allAlertsOff = true
        policy.setOn(false, for: Broker.Category.pumpAlert)
        policy.setOn(false, for: Broker.Category.pumpCgmAlert)
        for alert in PumpAlertSwitch.allCases { policy.setOn(false, for: alert) }
        for alert in [
            Self.alert(.alarm, 2), Self.alert(.alert, 0), Self.alert(.alert, 51), Self.alert(.cgmAlert, 1),
            Self.alert(.cgmAlert, 14), Self.alert(.reminder, 3)
        ] {
            #expect(Self.delivers(alert, policy, ceiling: .critical), "\(alert.kind) \(alert.id)")
            #expect(!Self.delivers(alert, policy), "a pump with its own screen: \(alert.kind) \(alert.id)")
        }
        #expect(policy.notifies(.pumpAlert, ceiling: .critical) && !policy.notifies(.pumpAlert, ceiling: .none))
        #expect(!policy.notifies(.pumpDisconnect, ceiling: .critical))
        #expect(!Broker.decide(.urgentLowGlucose, policy: policy, ceiling: .critical).deliver)
    }
}
