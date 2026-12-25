import RemoteProtocol
import Testing

@testable import RemoteClient
@testable import WatchContent

/// With the phone's switch on, a bolus is asked for only by whoever the watch knows: unlocked on the wrist, or with its
/// passcode entered now.
@MainActor
@Suite struct WearerCheckTests {
    private func checking() -> Watch {
        let watch = Watch()
        watch.checksWearer = true
        watch.config()
        watch.status()
        return watch
    }

    /// Off, as it is at first: 1, 2, 3 sends, passcode or none.
    @Test func offNothingIsAsked() {
        let watch = Watch()
        watch.mgdl = 110
        watch.status()
        watch.wearer.isPossible = false
        watch.wearer.says = false
        watch.send()
        #expect(watch.boluses.count == 1 && watch.wearer.asked == 0)
    }

    /// 3 U on the confirm, the watch's answer still to come after the third tap.
    private func waiting() -> Watch {
        let watch = checking()
        watch.mgdl = 110
        watch.status()
        watch.wearer.says = nil
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.confirm()
        return watch
    }

    @Test func nothingGoesUntilTheWatchSaysSo() {
        let watch = waiting()
        #expect(watch.boluses.isEmpty && watch.flow.isChecking && watch.flow.taps == 3)
        watch.flow.tap(1)
        watch.flow.tap(3)
        #expect(watch.wearer.asked == 1 && watch.flow.isChecking, "taps meanwhile do nothing")
        watch.wearer.answer(true)
        #expect(watch.boluses.count == 1 && watch.flow.step == nil && !watch.flow.isChecking)
        watch.wearer.answer(true)
        #expect(watch.boluses.count == 1, "once")
    }

    @Test func aNoSendsNothingAndSaysSo() {
        let watch = waiting()
        watch.wearer.answer(false)
        #expect(watch.boluses.isEmpty && watch.flow.step == .confirm && watch.flow.taps == 0)
        #expect(watch.flow.banner.shown?.isWarning == true)
        // The same dose may be confirmed again.
        watch.wearer.says = true
        watch.pass(1)
        watch.flow.closeBanner()
        watch.confirm()
        #expect(watch.boluses.count == 1)
    }

    /// Without a passcode the watch can't tell anyone apart, so the entry doesn't open, from the button or an alert.
    @Test func aWatchWithNoPasscodeNeverOpensTheEntry() {
        let watch = checking()
        watch.wearer.isPossible = false
        watch.flow.pressStart()
        #expect(watch.flow.step == nil && watch.flow.banner.shown?.text.contains("passcode") == true)
        watch.alerts = [alert("meal", .info, [.bolus, .dismiss], prefill: 30)]
        watch.status()
        watch.pass(2)
        watch.flow.pressCard()
        #expect(watch.flow.step == nil && watch.client.draft == nil)
    }

    /// The answer is for the dose the taps confirmed. Whatever became of that meanwhile, a late yes sends nothing.
    @Test(arguments: ["back", "split", "alert", "expired", "blocked", "away"])
    func aLateYesSendsNothingElse(_ change: String) {
        let watch = checking()
        watch.mgdl = 110
        watch.offer = ExtendedBolusOffer(longestSeconds: 8 * 3600, stepMilliunits: 50)
        watch.status()
        watch.wearer.says = nil
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.confirm()
        #expect(watch.flow.isChecking)
        switch change {
        case "back": watch.flow.back()
        case "split": watch.flow.extend(watch.flow.extendStart)
        case "alert":
            watch.alerts = [alert("low", .critical)]
            watch.status()
        case "expired": watch.sleep(Double(ArmedDose.lifetimeSeconds) + 1)
        case "blocked":
            watch.block = .pumpNotConnected
            watch.status()
        default:
            watch.flow.looking(false)
            watch.sleep(Double(ArmedDose.lifetimeSeconds) + 1)
            watch.flow.looking(true)
        }
        watch.wearer.answer(true)
        #expect(watch.boluses.isEmpty, "\(change)")
        #expect(watch.flow.taps == 0 && !watch.flow.isChecking)
    }

    /// Typing the passcode takes the app out of the front for a moment.
    @Test func thePasscodeCanBeTypedMeanwhile() {
        let watch = waiting()
        watch.flow.looking(false)
        watch.sleep(6)
        watch.wearer.answer(true)
        #expect(watch.boluses.count == 1)
        watch.flow.looking(true)
        #expect(watch.boluses.count == 1 && watch.flow.step == nil)
    }

    @Test func cancelNeverAsks() {
        let watch = checking()
        watch.mgdl = 110
        watch.status()
        watch.send()
        watch.wearer.says = false
        watch.wearer.isPossible = false
        let asked = watch.wearer.asked
        watch.flow.pressCancel()
        #expect(watch.cancels == 1 && watch.wearer.asked == asked)
    }
}

/// The Bolus control opens the app, usually before the phone has answered.
@MainActor
@Suite struct OpenEntryTests {
    @Test func itWaitsForThePhoneAndThenOpens() {
        let watch = Watch(live: false)
        watch.flow.looking(true)
        #expect(!watch.flow.openEntryWhenReady() && watch.flow.step == nil)
        watch.phone.connected = true
        watch.config()
        watch.status()
        #expect(watch.flow.openEntryWhenReady() && watch.flow.step == .entry)
        #expect(watch.boluses.isEmpty)
    }

    /// Swiping away while it waits gives it up, rather than being pulled back each second.
    @Test func swipingAwayGivesItUp() {
        let watch = Watch()
        watch.phone.connected = false
        watch.pass(1, quiet: true)
        #expect(!watch.flow.openEntryWhenReady())
        watch.flow.screen = .alerts
        #expect(watch.flow.openEntryWhenReady() && watch.flow.screen == .alerts && watch.flow.step == nil)
    }

    @Test func itOpensOverNothingElse() {
        let watch = Watch()
        watch.enabled = false
        watch.config()
        #expect(watch.flow.openEntryWhenReady() && watch.flow.step == nil, "bolusing is off")
        watch.enabled = true
        watch.config()
        watch.alerts = [alert("low", .critical)]
        watch.status()
        #expect(watch.flow.openEntryWhenReady() && watch.flow.step == nil, "an alert is up")
    }
}
