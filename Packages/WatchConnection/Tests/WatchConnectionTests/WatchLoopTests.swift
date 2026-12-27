import Foundation
import RemoteProtocol
import Testing
import faBolusCore

@testable import PhoneApp
@testable import RemoteClient

/// The Apple Watch's whole side against the phone's, over a connection that fails in the ways WatchConnectivity does.
@MainActor
@Suite(.serialized) struct WatchLoopTests {
    @Test func aBolusFromTheWatchIsDelivered() async {
        let loop = await WatchLoop()
        loop.deliver(units: 500)
        #expect(await loop.until { loop.watch.sent?.stage == .phone(.delivered) })
        #expect(loop.initiated == 1)
        #expect(loop.phoneWakes > 0, "a message that wakes the phone keeps it awake to act")
        await loop.model.shutdown()
    }

    /// With its switch off, the watch offers none, and a request it sends anyway reaches no pump.
    @Test func withItsSwitchOffNothingReachesThePump() async {
        let loop = await WatchLoop(bolus: false)
        #expect(loop.watch.startBlock == .off)
        loop.arm(units: 500)
        #expect(!loop.confirm())
        // From a watch app that thought it was on.
        loop.devices.watch.send(
            RemoteMessage.bolus(
                BolusRequestPayload(
                    requestId: "forged", sentAt: Int(loop.mock.clock.date.timeIntervalSince1970),
                    amount: .units(milliunits: 500), glucoseMgdl: nil, includeStaleGlucose: false, noScreenPump: true)
            ).wire.json
        ) { _ in }
        await loop.run(10)
        #expect(loop.initiated == 0)
        await loop.model.shutdown()
    }

    /// Lost, doubled, unanswered or held back and reordered, one confirmed dose is one bolus and the watch learns how it
    /// ended.
    @Test(arguments: ["lost", "doubled", "unanswered", "reordered"])
    func aBadConnectionStillGivesOneBolus(_ fault: String) async {
        let loop = await WatchLoop()
        switch fault {
        case "lost":
            loop.devices.toPhone = { kind, n in kind == .bolus && n < 2 ? .lose : .none }
            loop.devices.toWatch = { kind, n in kind == .bolusOutcome && n < 2 ? .lose : .none }
        case "doubled":
            loop.devices.toPhone = { _, _ in .double }
            loop.devices.toWatch = { _, _ in .double }
        case "unanswered":
            loop.devices.toPhone = { _, _ in .loseAnswer }
            loop.devices.toWatch = { kind, n in kind == .bolusOutcome && n < 3 ? .loseAnswer : .none }
        default: loop.devices.toWatch = { kind, n in kind == .bolusOutcome && n < 2 ? .hold : .none }
        }
        loop.deliver(units: 500)
        #expect(await loop.until(150) { loop.watch.sent?.stage == .phone(.delivered) })
        loop.devices.release(reversed: true)
        await loop.run(3)
        #expect(loop.watch.sent?.stage == .phone(.delivered))
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    /// Out of range, a confirmed dose isn't sent, isn't queued, and never goes once the phone is back.
    @Test func aBolusIsNeverQueued() async {
        let loop = await WatchLoop()
        loop.arm(units: 500)
        loop.devices.move(inRange: false)
        #expect(loop.watch.startBlock == .phoneNotConnected)
        #expect(!loop.confirm())
        #expect(loop.watch.sent == nil)
        loop.devices.move(inRange: true)
        await loop.run(30)
        #expect(loop.initiated == 0 && loop.devices.sent(.bolus) == 0)
        await loop.model.shutdown()
    }

    /// The range is lost with the request on its way: the watch asks again when it is back, within the two minutes the
    /// phone takes one for, and gets one bolus.
    @Test func aRequestCutOffIsAskedAgain() async {
        let loop = await WatchLoop()
        loop.devices.toPhone = { kind, n in kind == .bolus && n == 0 ? .lose : .none }
        loop.deliver(units: 500)
        loop.devices.move(inRange: false)
        await loop.run(20)
        #expect(loop.watch.sent?.stage == .sending)
        loop.devices.move(inRange: true)
        #expect(await loop.until { loop.watch.sent?.stage == .phone(.delivered) })
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    /// A message held on the way for over two minutes is refused, however it got there.
    @Test func aLateRequestIsNeverDelivered() async {
        let loop = await WatchLoop()
        loop.devices.toPhone = { kind, _ in kind == .bolus ? .hold : .none }
        loop.deliver(units: 500)
        await loop.run(125)
        loop.devices.release()
        await loop.run(20)
        #expect(loop.initiated == 0)
        #expect(loop.watch.sent?.stage == .phone(.failed))
        await loop.model.shutdown()
    }

    /// The wrist drops at each step of a bolus. Before the last tap nothing is sent; after it, the bolus goes on without
    /// the watch, which says how it ended once it is raised.
    @Test(arguments: ["entry", "confirm", "sending", "delivering"])
    func theWristDropsAtEachStep(_ step: String) async {
        let loop = await WatchLoop()
        switch step {
        case "entry":
            loop.watch.beginBolus()
            loop.watch.edit { draft, facts in
                draft.setMode(.units)
                draft.setUnits(500, facts)
            }
        case "confirm": loop.arm(units: 500)
        default:
            loop.deliver(units: 500)
            if step == "delivering" {
                #expect(await loop.until { loop.watch.sent?.stage == .phone(.delivering) })
            }
        }
        await loop.settle()
        loop.dropWrist()
        await loop.run(step == "confirm" ? 130 : 20)
        let sent = step == "sending" || step == "delivering"
        #expect(loop.initiated == (sent ? 1 : 0))
        loop.raiseWrist()
        await loop.run(3)
        switch step {
        case "entry": #expect(loop.watch.draft?.unitsMilliunits == 500, "what was entered stays")
        case "confirm":
            #expect(loop.watch.armBlock == .expired)
            #expect(!loop.confirm())
        default: #expect(await loop.until(150) { loop.watch.sent?.stage == .phone(.delivered) })
        }
        #expect(loop.initiated == (sent ? 1 : 0))
        await loop.model.shutdown()
    }

    /// watchOS ends the app with its bolus going in: opened again it says how it ended, and sends nothing twice.
    @Test func theAppAsksAboutItsBolusAfterARestart() async {
        let loop = await WatchLoop()
        loop.deliver(units: 1000)
        #expect(await loop.until { loop.watch.sent?.stage == .phone(.delivering) })
        loop.relaunchWatchApp()
        #expect(loop.watch.sent?.stage == .phone(.delivering))
        #expect(await loop.until(200) { loop.watch.sent?.stage == .phone(.delivered) })
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    /// Cancel goes whenever the phone can be reached, and says so when it can't be.
    @Test func cancelIsNeverRefusedAndSaysWhenItDidntGo() async {
        let loop = await WatchLoop()
        loop.deliver(units: 5000)
        #expect(await loop.until { loop.mock.pump.activeBolus != nil })
        loop.devices.move(inRange: false)
        #expect(loop.watch.canCancel)
        loop.watch.cancelBolus()
        #expect(loop.watch.cancel == .notSent)
        #expect(loop.mock.pump.activeBolus != nil)
        loop.devices.move(inRange: true)
        // Turned off meanwhile: the way out stays open.
        loop.model.settings.appleWatchBolusEnabled = false
        loop.model.settings.remotesReadOnly = true
        await loop.model.settingsChanged()
        loop.watch.cancelBolus()
        #expect(await loop.until { loop.mock.pump.activeBolus == nil })
        #expect(await loop.until { loop.watch.sent?.stage == .phone(.stopped) })
        await loop.model.shutdown()
    }

    /// A cancel handed over and never answered isn't said to be under way.
    @Test func aCancelThatWasLostSaysSo() async {
        let loop = await WatchLoop()
        loop.deliver(units: 5000)
        #expect(await loop.until { loop.mock.pump.activeBolus != nil })
        loop.devices.toPhone = { kind, _ in kind == .cancel ? .lose : .none }
        loop.watch.cancelBolus()
        await loop.settle()
        #expect(loop.watch.cancel == .notSent)
        await loop.model.shutdown()
    }

    /// What the phone left shows at once, aged by its own times and marked by them, and no bolus starts on it.
    @Test func theLastStatusShowsBeforeThePhoneAnswers() async throws {
        let loop = await WatchLoop(open: false)
        loop.watch.start()
        await loop.run(400)
        #expect(loop.devices.keptCount > 0)
        let left = loop.devices.keptCount
        loop.devices.toPhone = { _, _ in .lose }
        loop.raiseWrist()
        let status = try #require(loop.watch.status)
        #expect(status.isKept && loop.watch.config != nil)
        #expect(status.payload.glucose?.value.mgdl == 120)
        #expect(loop.watch.startBlock == .phoneNotAnswering)
        #expect(!loop.watch.contact.isLive(now: loop.watch.now))
        loop.devices.toPhone = { _, _ in .none }
        #expect(await loop.until { loop.watch.status?.isKept == false && loop.watch.startBlock == nil })
        #expect(loop.devices.keptCount == left, "open, the watch app gets everything live")
        await loop.model.shutdown()
    }

    /// Nothing the phone left earlier changes what the watch knows of the phone's clock, which a request is dated by.
    @Test func aKeptStatusNeverDatesARequest() async throws {
        let loop = await WatchLoop()
        await loop.settle()
        loop.dropWrist()
        await loop.run(400)
        loop.raiseWrist()
        await loop.settle()
        #expect(await loop.until { loop.watch.startBlock == nil })
        let status = try #require(loop.watch.status)
        #expect(status.phoneNow(loop.watch.now) == loop.watch.now.wall)
        loop.deliver(units: 500)
        #expect(await loop.until { loop.watch.sent?.stage == .phone(.delivered) })
        await loop.model.shutdown()
    }

    /// Alerts the phone listed earlier may be gone, so none shows or is announced from what it left.
    @Test func noAlertIsAnnouncedFromAKeptStatus() async throws {
        let loop = await WatchLoop(open: false)
        var announced: [AlertItem] = []
        loop.watch.onAlerts = { announced += $0 }
        loop.watch.start()
        var status = StatusPayload(sentAt: 1_800_000_000, configRevision: "r", pumpLink: .connected, bolusBlock: nil)
        status.alerts = [
            AlertItem(id: "a", title: "Low", body: "", severity: .critical, intent: .alert, dismissable: true)
        ]
        loop.devices.phone.keep(.init(config: nil, status: RemoteMessage.status(status).wire.json))
        loop.devices.toPhone = { _, _ in .lose }
        loop.raiseWrist()
        #expect(loop.watch.status != nil && loop.watch.alerts.items.isEmpty && announced.isEmpty)
        await loop.model.shutdown()
    }
}
