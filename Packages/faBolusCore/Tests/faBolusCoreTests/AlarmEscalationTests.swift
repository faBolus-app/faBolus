import Foundation
import Testing

@testable import faBolusCore

/// How far an alert pushes past its first notification: the lowest of what its category asks, the pump's
/// ceiling, the user's setting and what iOS allows, and which channel an alarm sounds on. The ceiling here is
/// a test's own: no pump raises it yet.
@Suite struct AlarmEscalationTests {
    typealias B = NotificationBroker
    typealias C = NotificationBroker.Category

    static let everything = AlarmAvailability(criticalAlerts: true, alarms: true, sound: true)

    private func decide(
        _ c: C, _ severity: AlertSeverity = .critical, policy: AlertPolicy = AlertPolicy(),
        ceiling: AlertEscalation = .critical, availability: AlarmAvailability = everything, quiet: Bool = false
    ) -> B.Decision {
        B.decide(c, severity: severity, policy: policy, quiet: quiet, ceiling: ceiling, availability: availability)
    }

    @Test func whatEachCategoryAsksFor() {
        #expect(C.urgentLowGlucose.escalation(for: .warning) == .critical)
        #expect(C.pumpAlert.escalation(for: .critical) == .critical)
        #expect(C.pumpAlert.escalation(for: .warning) == .repeat)
        #expect(C.pumpAlert.escalation(for: .info) == AlertEscalation.none)
        #expect(C.pumpCgmAlert.escalation(for: .warning) == .repeat)
        #expect(C.pumpCgmAlert.maxEscalation == .repeat && C.bolusReconciliation.maxEscalation == .repeat)
        #expect(C.pumpAlert.maxEscalation == .critical && C.urgentLowGlucose.maxEscalation == .critical)
        #expect(C.bolusReconciliation.escalation(for: .warning) == .repeat)
        let escalating = Set(C.allCases.filter(\.canEscalate))
        #expect(escalating == [.urgentLowGlucose, .pumpAlert, .pumpCgmAlert, .bolusReconciliation])
    }

    /// Every combination of the four: the result is always their minimum, and an alarm's channel is the
    /// strongest one allowed and on.
    @Test func theLowestOfTheFourWins() {
        let availabilities = (0..<8).map {
            AlarmAvailability(criticalAlerts: $0 & 1 != 0, alarms: $0 & 2 != 0, sound: $0 & 4 != 0)
        }
        for ceiling in AlertEscalation.allCases {
            for limit in AlertEscalation.allCases {
                for availability in availabilities {
                    for off in [
                        Set<AlarmChannel>(), [.criticalAlert], [.criticalAlert, .alarm], Set(AlarmChannel.allCases)
                    ] {
                        var policy = AlertPolicy()
                        policy.setEscalationLimit(limit, for: .pumpAlert)
                        for channel in off { policy.setChannel(channel, on: false) }
                        let channel = AlarmChannel.allCases.first { availability.allows($0) && !off.contains($0) }
                        let iosAllows: AlertEscalation = channel == nil ? .repeat : .critical
                        let d = decide(.pumpAlert, policy: policy, ceiling: ceiling, availability: availability)
                        let expected = min(AlertEscalation.critical, ceiling, limit, iosAllows)
                        #expect(d.escalation == expected)
                        #expect(d.channel == (expected == .critical ? channel : nil))
                        // A pump alert that repeats comes through Focus like the app's own safety alerts.
                        #expect(d.level == (expected >= .repeat ? .timeSensitive : .active))
                    }
                }
            }
        }
    }

    @Test func channelsGoStrongestFirst() {
        #expect(decide(.urgentLowGlucose).channel == .criticalAlert)
        #expect(decide(.urgentLowGlucose, availability: .init(alarms: true, sound: true)).channel == .alarm)
        #expect(decide(.urgentLowGlucose, availability: .init(sound: true)).channel == .sound)
        // No channel: the alarm repeats as a notification instead.
        let none = decide(.urgentLowGlucose, availability: .none)
        #expect(none.escalation == .repeat && none.channel == nil && none.level == .timeSensitive)
    }

    /// A build without the entitlement (every self-build today) reads Critical Alerts as not allowed and falls
    /// back to an alarm, then the app's sound.
    @Test func withoutTheEntitlementAlarmsFallBack() {
        let noEntitlement = AlarmAvailability(criticalAlerts: false, alarms: true, sound: true)
        #expect(decide(.pumpAlert, availability: noEntitlement).channel == .alarm)
        var policy = AlertPolicy()
        policy.setChannel(.alarm, on: false)
        #expect(decide(.pumpAlert, policy: policy, availability: noEntitlement).channel == .sound)
    }

    @Test func aRepeatNeverHasAChannel() {
        let d = decide(.pumpAlert, .warning)
        #expect(d.escalation == .repeat && d.channel == nil)
        var limited = AlertPolicy()
        limited.setEscalationLimit(.repeat, for: .urgentLowGlucose)
        let low = decide(.urgentLowGlucose, policy: limited)
        #expect(low.escalation == .repeat && low.channel == nil)
    }

    /// Quiet mode quiets what would only repeat: posted passive, no repeat. What would sound as an alarm
    /// still does, since quiet mode follows a Focus such as Sleep; lowering the kind lets quiet mode take it.
    @Test func quietModeQuietsRepeatsButNotAlarms() {
        let alert = decide(.pumpAlert, .warning, quiet: true)
        #expect(alert.level == .passive && alert.escalation == AlertEscalation.none && alert.channel == nil)
        #expect(decide(.urgentLowGlucose, quiet: true).channel == .criticalAlert)
        // The urgent low is let through until the user says not to.
        var lowered = AlertPolicy()
        lowered.setAlertsWhileQuiet(false, for: .urgentLowGlucose)
        #expect(decide(.urgentLowGlucose, policy: lowered, quiet: true).channel == .criticalAlert)
        // Under a t:slim's ceiling nothing is an alarm, so quiet mode quiets it.
        #expect(
            decide(.urgentLowGlucose, policy: lowered, ceiling: AlertEscalation.none, quiet: true).level == .passive)
        lowered.setEscalationLimit(.repeat, for: .urgentLowGlucose)
        #expect(decide(.urgentLowGlucose, policy: lowered, quiet: true).level == .passive)
        var whileQuiet = AlertPolicy()
        whileQuiet.setAlertsWhileQuiet(true, for: .pumpAlert)
        #expect(decide(.pumpAlert, .warning, policy: whileQuiet, quiet: true).escalation == .repeat)
    }

    @Test func notifiesNeedsAllAlertsAndTheCategory() {
        var policy = AlertPolicy()
        #expect(policy.notifies(.pumpAlert))
        policy.allAlertsOff = true
        #expect(!policy.notifies(.pumpAlert) && policy.isOn(.pumpAlert))
        #expect(policy.notifies(.bolusReconciliation), "all alerts off leaves the bolus result")
    }

    /// Turning all alerts off silences everything but the bolus result, which answers the user's own dose and
    /// can't come from another app: it posts as it would with alerts on, at its own level and repeat.
    @Test func allAlertsOffSilencesEverythingButTheBolusResult() {
        let on = AlertPolicy()
        var policy = AlertPolicy()
        policy.allAlertsOff = true
        for c in C.allCases where c.deliversAsNotification && c.canBeTurnedOff {
            // A pump alert only the phone can clear still comes (`PumpAlertSwitchTests`).
            let d = decide(c, policy: policy, ceiling: c == .pumpAlert || c == .pumpCgmAlert ? .none : .critical)
            #expect(!d.deliver && d.reason == .allAlertsOff, "\(c.rawValue)")
        }
        for severity in AlertSeverity.allCases {
            for quiet in [false, true] {
                let off = decide(.bolusReconciliation, severity, policy: policy, quiet: quiet)
                #expect(off.deliver && off == decide(.bolusReconciliation, severity, policy: on, quiet: quiet))
            }
        }
        #expect(decide(.bolusReconciliation, .warning, policy: policy).level == .timeSensitive)
        #expect(decide(.bolusReconciliation, .warning, policy: policy).escalation == .repeat)
    }

    /// Don't repeat makes every repeating category come once, but the bolus result, which nothing silences,
    /// keeps repeating at the standard interval; the other intervals apply to every category alike.
    @Test func dontRepeatSparesTheBolusResult() {
        var policy = AlertPolicy()
        policy.repeatInterval = .never
        for c in C.allCases where c.canEscalate && c.canBeTurnedOff {
            #expect(policy.repeatSeconds(for: c) == nil, "\(c.rawValue)")
        }
        #expect(policy.repeatSeconds(for: .bolusReconciliation) == TimeInterval(5 * 60))
        policy.repeatInterval = .thirtyMinutes
        for c in C.allCases where c.canEscalate { #expect(policy.repeatSeconds(for: c) == TimeInterval(30 * 60)) }
    }

    @Test func settingsRoundTripAndDecodeTolerantly() throws {
        var policy = AlertPolicy()
        policy.allAlertsOff = true
        policy.setEscalationLimit(.repeat, for: .urgentLowGlucose)
        policy.setEscalationLimit(.none, for: .pumpAlert)
        policy.setChannel(.sound, on: false)
        policy.repeatInterval = .tenMinutes
        let again = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(policy))
        #expect(again == policy)
        // A limit for an unknown category or of an unknown level, and an unknown channel, are dropped.
        let json = """
            {"escalationLimits":{"urgentLowGlucose":1,"retired":0,"pumpAlert":9},"channelsOff":["alarm","pager"]}
            """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AlertPolicy.self, from: json)
        #expect(decoded.escalationLimit(for: .urgentLowGlucose) == .repeat)
        #expect(decoded.escalationLimit(for: .pumpAlert) == .critical)
        #expect(!decoded.isChannelOn(.alarm) && decoded.isChannelOn(.sound))
        #expect(!decoded.allAlertsOff)
        // A policy saved before the interval existed, or with one this build doesn't know, repeats every
        // 5 minutes.
        #expect(decoded.repeatInterval == .fiveMinutes)
        let later = try JSONDecoder().decode(
            AlertPolicy.self, from: #"{"repeatInterval":"thirtySeconds"}"#.data(using: .utf8)!)
        #expect(later.repeatInterval == .fiveMinutes)
        for interval in AlertPolicy.RepeatInterval.allCases {
            var p = AlertPolicy()
            p.repeatInterval = interval
            #expect(
                try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(p)).repeatInterval == interval)
        }
        #expect(AlertPolicy.RepeatInterval.allCases.map(\.seconds) == [120, 300, 600, 1800, nil])
        // Setting a limit back to as-far-as-it-asks stores nothing, so the default policy compares equal.
        var reset = AlertPolicy()
        reset.setEscalationLimit(.none, for: .pumpAlert)
        reset.setEscalationLimit(.critical, for: .pumpAlert)
        #expect(reset == AlertPolicy())
    }
}
