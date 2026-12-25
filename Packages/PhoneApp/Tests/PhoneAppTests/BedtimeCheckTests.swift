import Alerts
import Foundation
import Testing
import faBolusCore

@testable import PhoneApp

/// The bedtime check in the running app: a trigger reaches the alert pipeline as one notification, which
/// the watch mirrors, and a night warns once across a relaunch.
@MainActor
@Suite struct BedtimeCheckAppTests {
    /// Settings with `triggers` and a wake time eight hours from the pump's clock.
    func settings(_ triggers: Set<BedtimeCheckSettings.Trigger>, phone: Phone) -> BedtimeCheckSettings {
        let c = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: phone.mock.clock.date)
        let minutes = ((c.hour ?? 0) + 8) * 60 + (c.minute ?? 0)
        // Not following the scripted pump's Sleep schedule, whose end may be further than a night from the
        // mock's clock in some time zones.
        return BedtimeCheckSettings(triggers: triggers, wakeMinutes: minutes % 1440, wakeFollowsSleepSchedule: false)
    }

    func bedtimePosts(_ phone: Phone) async -> [AlertRequest] {
        await phone.notifications.added.filter { $0.category == .bedtimeCheck }
    }

    /// Launched and read: the pump's status has come in.
    func launched(_ phone: Phone) async -> AppModel {
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.battery != nil && model.pump.basalDeliveryState != nil })
        return model
    }

    func focus(_ on: Bool, _ phone: Phone, _ model: AppModel) async {
        var focus = NightFocus.saved(phone.settings)
        focus.bedtimeCheck = on
        focus.save(phone.settings)
        await phone.settle(model)
    }

    @Test func aFocusTurningOnSendsWhatTheCheckFound() async {
        let phone = Phone()
        phone.mock.pump.batteryPercent = 20
        let model = await launched(phone)
        model.settings.bedtimeCheck = settings([.focus], phone: phone)
        await phone.settle(model)
        #expect(await bedtimePosts(phone).isEmpty)
        await focus(true, phone, model)
        let posts = await bedtimePosts(phone)
        #expect(posts.count == 1)
        #expect(posts.first?.level == .timeSensitive && posts.first?.body.contains("20%") == true)
        // The watch mirrors it: it is in the alerts the host is told.
        #expect(model.alertSnapshot?.active.contains { $0.identifier == AlertEngine.bedtimeId } == true)

        // Once a night: the Focus going off and on again, or a relaunch, sends nothing more.
        await focus(false, phone, model)
        await focus(true, phone, model)
        #expect(await bedtimePosts(phone).count == 1)
        await model.shutdown()
        let again = await launched(phone)
        await focus(false, phone, again)
        await focus(true, phone, again)
        #expect(await bedtimePosts(phone).count == 1)
        await again.shutdown()
    }

    /// A Focus that starts the check and turns quiet mode on: by default the check's notice still alerts,
    /// while the rest comes silently.
    @Test func aFocusTurningOnQuietToo() async {
        let phone = Phone()
        phone.mock.pump.batteryPercent = 20
        let model = await launched(phone)
        model.settings.bedtimeCheck = settings([.focus], phone: phone)
        await phone.settle(model)
        NightFocus(bedtimeCheck: true, quietAlerts: true).save(phone.settings)
        await phone.settle(model)
        #expect(model.isQuiet)
        let posts = await bedtimePosts(phone)
        #expect(posts.count == 1 && posts.first?.level == .timeSensitive)
        await model.shutdown()
    }

    @Test func nothingToDoSendsNothing() async {
        let phone = Phone()
        let model = await launched(phone)
        model.settings.bedtimeCheck = settings([.focus], phone: phone)
        await focus(true, phone, model)
        #expect(await bedtimePosts(phone).isEmpty)
        #expect(model.bedtimeReport().issues.isEmpty)
        await model.shutdown()
    }

    @Test func controlIQSleepStartingSendsTheCheck() async {
        let phone = Phone()
        phone.mock.pump.reservoirUnits = 10
        phone.mock.pump.raisesNotices = true
        let model = await launched(phone)
        model.settings.bedtimeCheck = settings([.controlIQSleep], phone: phone)
        #expect(await phone.until(model) { model.pump.controlIQ?.value.activity == .normal })
        phone.mock.pump.controlIQUserMode = 1
        #expect(await phone.until(model) { model.pump.controlIQ?.value.activity == .sleep })
        await phone.settle(model)
        let posts = await bedtimePosts(phone)
        #expect(posts.count == 1)
        #expect(posts.first?.title == "Before bed: fill the cartridge")
        await model.shutdown()
    }

    @Test func aTriggerLeftOffSendsNothing() async {
        let phone = Phone()
        phone.mock.pump.batteryPercent = 20
        let model = await launched(phone)
        model.settings.bedtimeCheck = settings([.controlIQSleep], phone: phone)
        await focus(true, phone, model)
        #expect(await bedtimePosts(phone).isEmpty)
        await model.shutdown()
    }
}

/// Quiet mode in the running app: the switch or a Focus asking for it quiets what isn't let alert, and the
/// battery readings are recorded for the bedtime check.
@MainActor
@Suite struct QuietModeAppTests {
    @Test func aFocusOrTheSwitchQuietsWhatIsNotLetThrough() async {
        let phone = Phone()
        phone.mock.pump.raisesNotices = true
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.battery != nil })
        #expect(!model.isQuiet)
        var focus = NightFocus.saved(phone.settings)
        focus.quietAlerts = true
        focus.save(phone.settings)
        await phone.settle(model)
        #expect(model.isQuiet)
        phone.mock.pump.alertBitmap = 1  // Low insulin
        #expect(await phone.until(model) { await phone.notifications.added.contains { $0.category == .pumpAlert } })
        #expect(await phone.notifications.added.first { $0.category == .pumpAlert }?.level == .passive)
        // With quiet following a Focus off, the Focus doesn't quiet; the switch still does.
        model.settings.quietFollowsFocus = false
        await phone.settle(model)
        #expect(!model.isQuiet)
        model.settings.quietNow = true
        await phone.settle(model)
        #expect(model.isQuiet)
        await model.shutdown()
    }

    /// Quiet mode turned on by hand ends by itself at its time, over a relaunch too.
    @Test func quietTurnedOnByHandEndsAtItsTime() async {
        let phone = Phone()
        phone.mock.pump.raisesNotices = true
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.battery != nil })
        let end = model.now.addingTimeInterval(600)
        model.turnOnQuiet(until: end)
        await phone.settle(model)
        #expect(model.quietReason == .byHand(until: end))
        await model.shutdown()
        let again = await phone.launch()
        #expect(again.quietReason == .byHand(until: end))
        await phone.run(again, for: 601)
        #expect(!again.isQuiet)
        phone.mock.pump.alertBitmap = 1  // Low insulin
        #expect(await phone.until(again) { await phone.notifications.added.contains { $0.category == .pumpAlert } })
        #expect(await phone.notifications.added.first { $0.category == .pumpAlert }?.level == .active)
        // The switch follows once the app looks again.
        await again.sceneChanged(active: true)
        #expect(!again.settings.quietNow && again.settings.quietUntil == nil)
        await again.shutdown()
    }

    /// With both on, the Focus is why: ending the one turned on by hand changes nothing until the Focus ends.
    @Test func aFocusComesBeforeQuietTurnedOnByHand() async {
        let phone = Phone()
        let model = await phone.launch()
        model.turnOnQuiet(until: nil)
        NightFocus(quietAlerts: true).save(phone.settings)
        await phone.settle(model)
        // The switch still shows what goes on after the Focus.
        #expect(model.quietReason == .focus && model.quietSetByHand)
        NightFocus().save(phone.settings)
        await phone.settle(model)
        #expect(model.quietReason == .byHand(until: nil))
        model.turnOffQuiet()
        #expect(!model.isQuiet)
        await model.shutdown()
    }

    /// A kind faBolus won't send has nothing to alert while quiet: its switch is greyed out. The bedtime check
    /// sends only once something starts it.
    @Test func aKindThatIsntSentHasNothingToAlertWhileQuiet() async {
        let phone = Phone()
        let model = await phone.launch()
        var policy = AlertPolicy()
        #expect(model.sends(.pumpAlert, policy: policy))
        #expect(!model.sends(.bedtimeCheck, policy: policy))
        model.settings.bedtimeCheck.triggers = [.time]
        #expect(model.sends(.bedtimeCheck, policy: policy))
        policy.setOn(false, for: .bedtimeCheck)
        policy.setOn(false, for: .pumpAlert)
        #expect(!model.sends(.bedtimeCheck, policy: policy) && !model.sends(.pumpAlert, policy: policy))
        policy.pumpDisconnectDelay = .never
        #expect(!model.sends(.pumpDisconnect, policy: policy))
        await model.shutdown()
    }

    @Test func batteryReadingsAreRecorded() async {
        let phone = Phone()
        phone.mock.pump.raisesNotices = true
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.battery != nil })
        phone.mock.pump.batteryPercent = 79
        #expect(await phone.until(model) { model.batteryLog.last?.percent == 79 })
        #expect(model.batteryLog.count >= 2)
        // Kept across a relaunch.
        await model.shutdown()
        let again = await phone.launch()
        #expect(again.batteryLog.contains { $0.percent == 79 })
        await again.shutdown()
    }
}
