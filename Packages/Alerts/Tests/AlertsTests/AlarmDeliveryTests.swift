import Foundation
import Testing
import UserNotifications
import faBolusCore

@testable import Alerts

/// Alerts that repeat until acknowledged and sound past their notification, for a pump without its own
/// screen. No pump raises the ceiling yet, so these tests set their own; under a t:slim's (`.none`) nothing
/// changes.
@Suite struct AlarmDeliveryTests {
    static let alarm = PumpAlert(id: 3, kind: .alarm, title: "Occlusion", detail: "Check the site")
    static let alert = PumpAlert(id: 5, kind: .alert, title: "Low insulin", detail: "20 U left")
    static let reminder = PumpAlert(id: 7, kind: .reminder, title: "Site change")
    static var alarmId: String { AlertEngine.pumpAlertIdentifier(alarm) }
    static var alarmRepeat: String { AlertEngine.repeatIdentifier(alarmId) }

    /// Notifications allowed, with Critical Alerts as iOS reports them.
    static func permission(critical: NotificationPermission.Setting = .notSupported) -> NotificationPermission {
        NotificationPermission(
            authorization: .authorized, alerts: .enabled, timeSensitive: .enabled, criticalAlerts: critical)
    }

    /// A phone where iOS allows `critical`, `alarms` and the app's sound, under a pump whose ceiling is
    /// `ceiling`.
    func launch(
        ceiling: AlertEscalation = .critical, critical: NotificationPermission.Setting = .notSupported,
        alarms: NotificationPermission.Alarms = .authorized, sound: Bool = true, policy: AlertPolicy? = nil
    ) async -> Harness {
        let scheduler = FakeScheduler()
        await scheduler.setPermission(Self.permission(critical: critical))
        let store = MemoryAlertStore()
        if let policy { try? store.savePolicy(policy) }
        return await Harness.launch(
            store: store, scheduler: scheduler, alarms: FakeAlarms(canPlaySound: sound, authorization: alarms),
            before: { await $0.escalationCeilingChanged(ceiling) })
    }

    // MARK: - The t:slim

    /// A t:slim's ceiling is `.none`: with every channel allowed, its alarms post one notification at the
    /// level they always had, with no repeat and nothing sounding.
    @Test func aPumpWithItsOwnScreenBehavesAsBefore() async {
        let h = await launch(ceiling: PumpCapabilities.tslimX2.maxAlertEscalation, critical: .enabled)
        await h.send(.alertsChanged([Self.alarm, Self.alert]))
        let held = await h.scheduler.held
        #expect(Set(held.keys) == [Self.alarmId, AlertEngine.pumpAlertIdentifier(Self.alert)])
        for request in held.values {
            #expect(request.level == .active && request.escalation == .none && request.channel == nil)
            #expect(request.presentedLevel == .active)
            #expect(
                AlertNotificationCategories.userInfo(for: request)[AlertNotificationCategories.acknowledgeKey] == nil)
        }
        #expect(await h.alarms?.started.isEmpty == true)
    }

    // MARK: - Channels

    /// Each combination of the entitlement (Critical Alerts reading enabled), AlarmKit's permission and the
    /// app's sound picks the strongest channel; with none, the alarm repeats as a time-sensitive notification.
    @Test func theChannelForEachCombination() async {
        let cases: [(NotificationPermission.Setting, NotificationPermission.Alarms, Bool, AlarmChannel?)] = [
            (.enabled, .authorized, true, .criticalAlert),
            (.enabled, .unavailable, false, .criticalAlert),
            // The entitlement, but the user turned Critical Alerts off.
            (.disabled, .authorized, true, .alarm),
            // No entitlement: every self-build today.
            (.notSupported, .authorized, true, .alarm),
            (.notSupported, .denied, true, .sound),
            (.notSupported, .unavailable, true, .sound),
            (.notSupported, .notDetermined, false, nil)
        ]
        for (critical, alarms, sound, expected) in cases {
            let h = await launch(critical: critical, alarms: alarms, sound: sound)
            await h.send(.alertsChanged([Self.alarm]))
            let base = await h.scheduler.held[Self.alarmId]
            let repeating = await h.scheduler.held[Self.alarmRepeat]
            #expect(base?.channel == expected, "\(critical) \(alarms) \(sound)")
            #expect(repeating?.repeatsFor == Self.alarmId)
            #expect(repeating?.repeatInterval == TimeInterval(5 * 60), "the standard interval")
            #expect(base?.escalation == (expected == nil ? .repeat : .critical))
            // Only a Critical Alert is shown as one; anything else comes time-sensitive.
            #expect(base?.presentedLevel == (expected == .criticalAlert ? .critical : .timeSensitive))
            let sounding = await h.alarms?.sounding ?? [:]
            switch expected {
            case .alarm?, .sound?: #expect(sounding == [Self.alarmRepeat: expected!])
            case .criticalAlert?, nil: #expect(sounding.isEmpty, "the notification itself sounds, or nothing does")
            }
        }
    }

    /// The user's switches: a channel turned off falls to the next, and a category's limit lowers it.
    @Test func theUsersSwitchesChooseTheChannel() async {
        var noAlarm = AlertPolicy()
        noAlarm.setChannel(.alarm, on: false)
        var h = await launch(policy: noAlarm)
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.scheduler.held[Self.alarmRepeat]?.channel == .sound)

        var repeatOnly = AlertPolicy()
        repeatOnly.setEscalationLimit(.repeat, for: .pumpAlert)
        h = await launch(policy: repeatOnly)
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.scheduler.held[Self.alarmRepeat]?.channel == nil)
        #expect(await h.alarms?.sounding.isEmpty == true)

        var once = AlertPolicy()
        once.setEscalationLimit(.none, for: .pumpAlert)
        h = await launch(policy: once)
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.scheduler.held[Self.alarmRepeat] == nil)
        #expect(await h.scheduler.held[Self.alarmId]?.escalation == AlertEscalation.none)
    }

    /// The pump's ceiling caps it: a ceiling of `.repeat` repeats without an alarm.
    @Test func theCeilingCapsIt() async {
        let h = await launch(ceiling: .repeat)
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.scheduler.held[Self.alarmRepeat]?.escalation == .repeat)
        #expect(await h.alarms?.sounding.isEmpty == true)
    }

    /// An alert repeats; a reminder notifies once.
    @Test func severityDecidesHowFar() async {
        let h = await launch()
        await h.send(.alertsChanged([Self.alert, Self.reminder]))
        let alertId = AlertEngine.pumpAlertIdentifier(Self.alert)
        let reminderId = AlertEngine.pumpAlertIdentifier(Self.reminder)
        #expect(await h.scheduler.held[AlertEngine.repeatIdentifier(alertId)]?.escalation == .repeat)
        #expect(await h.scheduler.held[AlertEngine.repeatIdentifier(reminderId)] == nil)
        #expect(await h.scheduler.held[reminderId]?.level == .active)
    }

    // MARK: - Repeat until acknowledged

    @Test func itRepeatsUntilAcknowledgedAndAcknowledgingStopsEveryChannel() async {
        let h = await launch()
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.alarms?.sounding[Self.alarmRepeat] == .alarm)
        let active = await h.coordinator.snapshot.active
        #expect(active.map(\.identifier) == [Self.alarmId], "the repeat isn't an alert of its own")
        #expect(active.first?.repeatsUntilAcknowledged == true)

        await h.coordinator.acknowledge(Self.alarmId)
        #expect(await h.scheduler.removed == [Self.alarmRepeat])
        #expect(await h.alarms?.sounding.isEmpty == true)
        #expect(await h.alarms?.stopped == [Self.alarmRepeat])
        #expect(await h.scheduler.held[Self.alarmId] != nil, "the notification stays while the alarm holds")
        #expect(await h.coordinator.snapshot.active.first?.repeatsUntilAcknowledged == false)

        // Still acknowledged on the next read, and after a relaunch.
        await h.send(.alertsChanged([Self.alarm]))
        let again = await h.relaunch()
        await again.send(.alertsChanged([Self.alarm]))
        #expect(await again.scheduler.held[Self.alarmRepeat] == nil)
    }

    /// A response to the repeat's notification acknowledges the alert it repeats.
    @Test func acknowledgingTheRepeatAcknowledgesTheAlert() async {
        let h = await launch()
        await h.send(.alertsChanged([Self.alarm]))
        let repeating = await h.scheduler.held[Self.alarmRepeat]!
        let info = AlertNotificationCategories.userInfo(for: repeating)
        #expect(AlertNotificationCategories.alertToAcknowledge(userInfo: info) == Self.alarmId)
        await h.coordinator.acknowledge(Self.alarmRepeat)
        #expect(await h.scheduler.held[Self.alarmRepeat] == nil)
        #expect(await h.alarms?.sounding.isEmpty == true)
    }

    /// The alarm ending stops it; one that comes back repeats again.
    @Test func anAlarmThatEndsStopsAndOneThatReturnsRepeatsAgain() async {
        let h = await launch()
        await h.send(.alertsChanged([Self.alarm]))
        await h.coordinator.acknowledge(Self.alarmId)
        await h.send(.alertsChanged([]))
        #expect(await h.scheduler.held.isEmpty)
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.scheduler.held[Self.alarmRepeat] != nil)
        #expect(await h.alarms?.sounding[Self.alarmRepeat] == .alarm)
        await h.send(.alertsChanged([]))
        #expect(await h.alarms?.sounding.isEmpty == true)
    }

    /// A repeat comes again at the interval the user chose, as a notification and as the app's own sound;
    /// the standard is 5 minutes.
    @Test func eachIntervalSchedulesRepeatsAtThatSpacing() async throws {
        #expect(AlertPolicy().repeatInterval == .fiveMinutes)
        let alertRepeat = AlertEngine.repeatIdentifier(AlertEngine.pumpAlertIdentifier(Self.alert))
        let cases: [(AlertPolicy.RepeatInterval?, TimeInterval)] = [
            (nil, 5 * 60), (.twoMinutes, 2 * 60), (.fiveMinutes, 5 * 60), (.tenMinutes, 10 * 60),
            (.thirtyMinutes, 30 * 60)
        ]
        for (interval, spacing) in cases {
            var policy = AlertPolicy()
            if let interval { policy.repeatInterval = interval }
            let h = await launch(alarms: .denied, policy: policy)
            await h.send(.alertsChanged([Self.alarm, Self.alert]))
            let repeating = try #require(await h.scheduler.held[alertRepeat])
            #expect(repeating.escalation == .repeat && repeating.level == .timeSensitive)
            #expect(repeating.repeatInterval == spacing, "\(String(describing: interval))")
            let trigger = try #require(AlertNotificationCategories.trigger(for: repeating, now: h.clock.now))
            #expect(trigger.repeats && trigger.timeInterval == spacing)
            // The alarm sounding with the app's own sound bursts at the same spacing.
            let sounding = try #require(await h.alarms?.started.first { $0.identifier == Self.alarmRepeat })
            #expect(sounding.channel == .sound && sounding.repeatInterval == spacing)
        }
    }

    /// Don't repeat: each alert posts once and isn't posted again, on every channel. A Critical Alert rings
    /// as its one notification; an iOS alarm rings once, until stopped; the app's own sound plays one burst.
    /// The alert can still be acknowledged in the app, and acknowledging stops a ringing alarm.
    @Test func dontRepeatPostsOnceOnEveryChannel() async throws {
        var policy = AlertPolicy()
        policy.repeatInterval = .never
        let alertId = AlertEngine.pumpAlertIdentifier(Self.alert)
        let cases: [(NotificationPermission.Setting, NotificationPermission.Alarms, Bool, AlarmChannel?)] = [
            (.enabled, .authorized, true, .criticalAlert),
            (.notSupported, .authorized, true, .alarm),
            (.notSupported, .denied, true, .sound),
            (.notSupported, .denied, false, nil)
        ]
        for (critical, alarms, sound, channel) in cases {
            let h = await launch(critical: critical, alarms: alarms, sound: sound, policy: policy)
            await h.send(.alertsChanged([Self.alarm, Self.alert]))
            let held = await h.scheduler.held
            #expect(Set(held.keys) == [Self.alarmId, alertId], "one notification each, no repeat: \(channel as Any)")
            #expect(held[Self.alarmId]?.channel == channel)
            let started = await h.alarms?.started ?? []
            switch channel {
            case .alarm?, .sound?:
                #expect(started.map(\.identifier) == [Self.alarmRepeat])
                #expect(started.first?.repeatInterval == nil, "rings once")
            case .criticalAlert?, nil:
                #expect(started.isEmpty)
            }
            let active = await h.coordinator.snapshot.active
            #expect(
                active.filter(\.repeatsUntilAcknowledged).map(\.identifier).sorted() == [Self.alarmId, alertId].sorted()
            )
            // Nothing comes back on a later tick, and acknowledging stops what rings.
            await h.coordinator.tick()
            #expect(Set(await h.scheduler.held.keys) == [Self.alarmId, alertId])
            await h.coordinator.acknowledge(Self.alarmId)
            #expect(await h.alarms?.sounding.isEmpty == true)
        }
    }

    /// An unknown bolus outcome still repeats under Don't repeat, every 5 minutes: it blocks the next bolus,
    /// and nothing silences it. Its own row is how the user stops it.
    @Test func anUnknownOutcomeStillRepeatsUnderDontRepeat() async throws {
        var policy = AlertPolicy()
        policy.repeatInterval = .never
        let h = await launch(policy: policy)
        let request = Fixtures.request()
        let key = request.ledgerKey
        let repeatId = AlertEngine.repeatIdentifier(AlertEngine.bolusIdentifier(key))
        _ = try await h.ledger.begin(request, now: h.clock.now)
        _ = try await h.ledger.markAccepted(key, bolusId: 7, pumpKey: "pump", pumpClock: 100, now: h.clock.now)
        await h.send(.bolusOutcome(key, .accepted))
        _ = try await h.ledger.markUnknown(key, now: h.clock.now)
        await h.send(.bolusOutcome(key, .unknown(since: h.clock.now)))
        #expect(await h.scheduler.held[repeatId]?.repeatInterval == TimeInterval(5 * 60))
    }

    /// A repeat already sounding keeps its spacing when the interval changes, as it keeps its channel and
    /// level, so changing the setting never stops and restarts an alarm; the next one takes the new interval.
    @Test func changingTheIntervalAppliesToTheNextRepeat() async throws {
        let h = await launch()
        await h.send(.alertsChanged([Self.alarm]))
        var policy = await h.coordinator.policy
        policy.repeatInterval = .twoMinutes
        await h.coordinator.setPolicy(policy)
        #expect(await h.scheduler.held[Self.alarmRepeat]?.repeatInterval == TimeInterval(5 * 60))
        await h.send(.alertsChanged([]))
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.scheduler.held[Self.alarmRepeat]?.repeatInterval == TimeInterval(2 * 60))
    }

    /// The category or every alert turned off doesn't stop the alarm of a pump with no screen: hidden, it couldn't be
    /// cleared.
    @Test func turningAlertsOffKeepsAnAlarmOnlyThePhoneCanClear() async {
        let changes: [(inout AlertPolicy) -> Void] = [
            { $0.setOn(false, for: .pumpAlert) }, { $0.allAlertsOff = true }
        ]
        for change in changes {
            let h = await launch()
            await h.send(.alertsChanged([Self.alarm]))
            var policy = await h.coordinator.policy
            change(&policy)
            await h.coordinator.setPolicy(policy)
            #expect(await h.scheduler.held[Self.alarmRepeat] != nil)
        }
    }

    /// Setting the repeat to once stops the alarm at once.
    @Test func turningItOffStopsTheAlarm() async {
        let changes: [(inout AlertPolicy) -> Void] = [
            { $0.setEscalationLimit(.none, for: .pumpAlert) }
        ]
        for change in changes {
            let h = await launch()
            await h.send(.alertsChanged([Self.alarm]))
            var policy = await h.coordinator.policy
            change(&policy)
            await h.coordinator.setPolicy(policy)
            #expect(await h.scheduler.held[Self.alarmRepeat] == nil)
            #expect(await h.alarms?.sounding.isEmpty == true)
        }
    }

    /// Turning off the channel an alarm is sounding on moves it to the next channel.
    @Test func turningOffItsChannelMovesItToTheNext() async {
        let h = await launch()
        await h.send(.alertsChanged([Self.alarm]))
        var policy = await h.coordinator.policy
        policy.setChannel(.alarm, on: false)
        await h.coordinator.setPolicy(policy)
        #expect(await h.alarms?.sounding == [Self.alarmRepeat: .sound])
    }

    /// Re-judging what is already sounding never stops and restarts it: not a repeated read of the same
    /// alerts, not iOS's permissions changing, not a relaunch.
    @Test func aStaleReEvaluationNeverRetractsASoundingAlarm() async {
        let h = await launch()
        await h.send(.alertsChanged([Self.alarm]))
        await h.scheduler.clearCalls()
        await h.alarms?.clear()
        await h.send(.alertsChanged([Self.alarm]))
        await h.coordinator.tick()
        await h.alarms?.setAuthorization(.denied)
        await h.coordinator.tick()
        let again = await h.relaunch()
        await again.send(.alertsChanged([Self.alarm]))
        #expect(await again.scheduler.calls.isEmpty)
        #expect(await again.alarms?.stopped.isEmpty == true)
        #expect(await again.alarms?.started.isEmpty == true)
        #expect(await again.coordinator.escalationCeiling == .critical, "the ceiling is saved")
    }

    /// The backup urgent low sounds as an alarm too, and stays sounding across repeated readings.
    @Test func theUrgentLowIsAnAlarm() async {
        let h = await launch()
        let now = h.clock.now
        let low = GlucoseSourceState(
            latest: GlucoseSample(mgdl: 50, date: now, sourceID: "dexcom-share"), status: .connected)
        await h.coordinator.backupGlucoseChanged(low)
        let id = AlertEngine.repeatIdentifier(UrgentLowAlarm.dedupeKey)
        #expect(await h.alarms?.sounding[id] == .alarm)
        await h.alarms?.clear()
        await h.coordinator.backupGlucoseChanged(low)
        #expect(await h.alarms?.stopped.isEmpty == true)
    }

    /// An unknown bolus outcome repeats until acknowledged; its settlement, an announcement, never does.
    @Test func anUnknownOutcomeRepeatsButItsSettlementDoesnt() async throws {
        let h = await launch()
        let request = Fixtures.request()
        let key = request.ledgerKey
        let id = AlertEngine.bolusIdentifier(key)
        _ = try await h.ledger.begin(request, now: h.clock.now)
        _ = try await h.ledger.markAccepted(key, bolusId: 7, pumpKey: "pump", pumpClock: 100, now: h.clock.now)
        await h.send(.bolusOutcome(key, .accepted))
        _ = try await h.ledger.markUnknown(key, now: h.clock.now)
        await h.send(.bolusOutcome(key, .unknown(since: h.clock.now)))
        #expect(await h.scheduler.held[AlertEngine.repeatIdentifier(id)]?.escalation == .repeat)
        _ = try await h.ledger.markDeliveredFromHistory(key, units: 2, historyPumpKey: "pump", now: h.clock.now)
        await h.send(.bolusOutcome(key, .delivered(units: 2)))
        #expect(await h.scheduler.held[AlertEngine.repeatIdentifier(id)] == nil)
        #expect(await h.scheduler.held[id]?.escalation == AlertEscalation.none)
        #expect(await h.scheduler.held[id]?.title == "Bolus delivered")
    }

    /// Quiet mode posts a quieted alert silently and doesn't repeat it; an alarm still sounds.
    @Test func quietModeQuietsAlertsButNotAlarms() async {
        let h = await launch()
        await h.coordinator.quietChanged(true)
        await h.send(.alertsChanged([Self.alarm, Self.alert]))
        let alertId = AlertEngine.pumpAlertIdentifier(Self.alert)
        #expect(await h.scheduler.held[alertId]?.level == .passive)
        #expect(await h.scheduler.held[AlertEngine.repeatIdentifier(alertId)] == nil)
        #expect(await h.alarms?.sounding[Self.alarmRepeat] == .alarm)
    }

    /// An alarm sounding with the app's own sound starts again after a relaunch, since its player ended with
    /// the process; an iOS alarm, which lives in the system, isn't touched.
    @Test func theAppsOwnSoundStartsAgainAfterARelaunch() async {
        let h = await launch(alarms: .denied)
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.alarms?.sounding[Self.alarmRepeat] == .sound)
        await h.alarms?.clear()
        let again = await h.relaunch()
        #expect(await again.alarms?.started.map(\.identifier) == [Self.alarmRepeat])
    }

    /// Under Don't repeat the app's sound plays its one burst and doesn't come back, a relaunch included.
    @Test func aSoundThatPlaysOnceDoesntStartAgainAfterARelaunch() async {
        var policy = AlertPolicy()
        policy.repeatInterval = .never
        let h = await launch(alarms: .denied, policy: policy)
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.alarms?.started.map(\.identifier) == [Self.alarmRepeat])
        await h.alarms?.clear()
        let again = await h.relaunch()
        #expect(await again.alarms?.started.isEmpty == true)
    }

    /// Forgetting the pump forgets its ceiling.
    @Test func forgettingThePumpResetsTheCeiling() async {
        let h = await launch()
        await h.coordinator.pairingForgotten()
        #expect(await h.coordinator.escalationCeiling == AlertEscalation.none)
    }

    /// The permission the snapshot shows reads the alarms' permission and sound, and asking for alarm
    /// permission asks once.
    @Test func thePermissionShowsTheAlarmChannels() async {
        let h = await launch(critical: .enabled, alarms: .notDetermined)
        var permission = await h.coordinator.snapshot.permission
        #expect(permission.criticalAlerts == .enabled && permission.alarms == .notDetermined && permission.inAppSound)
        #expect(permission.alarmAvailability == AlarmAvailability(criticalAlerts: true, alarms: false, sound: true))
        await h.coordinator.requestAlarmAuthorization()
        permission = await h.coordinator.snapshot.permission
        #expect(permission.alarms == .authorized)
        #expect(await h.alarms?.requests == 1)
        var allOff = AlertPolicy()
        for channel in AlarmChannel.allCases { allOff.setChannel(channel, on: false) }
        #expect(permission.noAudibleChannel(policy: allOff))
        #expect(!permission.noAudibleChannel(policy: AlertPolicy()))
    }

    /// Without notifications allowed a Critical Alert can't sound, so it falls to the next channel.
    @Test func criticalAlertsNeedNotificationsAllowed() {
        let denied = NotificationPermission(
            authorization: .denied, alerts: .disabled, timeSensitive: .disabled, criticalAlerts: .enabled,
            alarms: .authorized, inAppSound: true)
        #expect(denied.alarmAvailability == AlarmAvailability(criticalAlerts: false, alarms: true, sound: true))
    }

    /// The repeat re-alerts on a repeating trigger, and a Critical Alert plays the alarm sound.
    #if canImport(UserNotifications)
    @Test func theRepeatAndTheCriticalAlertAsIOSSeesThem() {
        let repeating = AlertRequest(
            identifier: Self.alarmRepeat, category: .pumpAlert, severity: .critical, level: .timeSensitive,
            escalation: .critical, channel: .criticalAlert, title: "t", body: "b", repeatsFor: Self.alarmId,
            repeatInterval: 30)
        let trigger = AlertNotificationCategories.trigger(for: repeating, now: Date())
        #expect(trigger?.repeats == true && trigger?.timeInterval == 60, "iOS's least repeat is a minute")
        let content = AlertNotificationCategories.content(for: repeating)
        #expect(content.interruptionLevel == .critical)
        #expect(content.sound != nil && content.sound != .default)
    }
    #endif
}
