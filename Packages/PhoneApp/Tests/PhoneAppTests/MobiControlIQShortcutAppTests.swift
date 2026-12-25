import Alerts
import Foundation
import PumpScript
import StatusContent
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp
@testable import PumpSession

/// Exercise and Sleep from a Shortcuts action, through the app: the Actions switch's path and policy, one write or
/// none, words from the pump's next read, a logbook entry for every run and a notice only for a failed one. A t:slim
/// gets nothing but the Live Activity's plain mark.
@MainActor
@Suite struct MobiControlIQShortcutAppTests {
    func connected(
        _ profile: ScriptedPump.Profile, automation: Bool = true, configure: (ScriptedPump) -> Void = { _ in }
    ) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        phone.mock.pump.controlIQEnabled = true
        configure(phone.mock.pump)
        let model = await phone.launch()
        model.settings.controlIQFollowsFocus = automation
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        _ = await phone.until(model) { model.pump.controlIQ != nil && model.pump.cgmSessionActive != nil }
        return (phone, model)
    }

    func notices(_ phone: Phone) async -> [String] {
        await phone.notifications.added.filter { $0.category == .controlIQFocus }.map(\.title)
    }

    func logged(_ title: String, _ model: AppModel) -> Bool {
        model.logbook.contains { $0.title == title && $0.detail.hasPrefix("From a Shortcut") }
    }

    func run(_ activity: ControlIQSwitch, on: Bool, _ phone: Phone, _ model: AppModel) async
        -> ControlIQActivityResult
    {
        var result = ControlIQActivityResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.runControlIQShortcut(activity, on: on) }
        return result
    }

    /// Launches faBolus again with a run already going, as a Shortcut that opens it does, and gives how the run
    /// ended and how long it took on the pump's clock, which moves until then.
    func launchedByARun(_ phone: Phone) async -> (AppModel, ControlIQActivityResult?, took: TimeInterval) {
        @MainActor final class Box { var result: ControlIQActivityResult? }
        let box = Box()
        let start = phone.mock.clock.date
        let model = await phone.launch(whileLaunching: { model in
            Task { @MainActor in
                // The run only lets the app take in the pump's events between looks; the loop below alone moves
                // the clock, so the run's wait is measured as the app would measure it.
                box.result = await model.runControlIQShortcut(.exercise, on: true) { _ in await phone.settle(model) }
            }
        })
        for _ in 0..<60 where box.result == nil { await phone.run(model, for: 1) }
        return (model, box.result, phone.mock.clock.date.timeIntervalSince(start))
    }

    /// A run that launches faBolus starts before the launch has loaded the pairing: it waits for the pump, then
    /// sends, rather than giving up at once as if no pump were paired. It asks for the reads it needs itself: the
    /// timed ones wait for the connection to hold, 20 s on a Mobi, too late for a run iOS ends after about 30 s.
    @Test func aRunThatLaunchesFaBolusSendsBeforeTheConnectionHolds() async {
        let (phone, first) = await connected(.mobi())
        // The pump has answered the write before, so the write isn't held as untested either.
        _ = await run(.exercise, on: true, phone, first)
        _ = await run(.exercise, on: false, phone, first)
        await first.shutdown()
        let (model, result, took) = await launchedByARun(phone)
        #expect(result == ControlIQActivityResult(succeeded: true, message: "Exercise started."))
        #expect(phone.mock.pump.modesSet == [3, 4, 3])
        #expect(took < 15)
        await model.shutdown()
    }

    /// The first Exercise or Sleep this pump is ever sent waits for the connection to hold, then goes.
    @Test func aFirstRunThatLaunchesFaBolusSendsOnceTheConnectionHolds() async {
        let (phone, first) = await connected(.mobi())
        await first.shutdown()
        let (model, result, _) = await launchedByARun(phone)
        #expect(result == ControlIQActivityResult(succeeded: true, message: "Exercise started."))
        #expect(phone.mock.pump.modesSet == [3])
        await model.shutdown()
    }

    /// A malfunction raised while faBolus wasn't running is known before the run judges: nothing is sent.
    @Test func aRunThatLaunchesFaBolusSeesAMalfunctionFirst() async {
        let (phone, first) = await connected(.mobi())
        await first.shutdown()
        phone.mock.pump.malfunctionBitmap = 1 << 9
        let (model, result, _) = await launchedByARun(phone)
        let said = "Nothing was sent: the pump reports a malfunction."
        #expect(result == ControlIQActivityResult(succeeded: false, message: said))
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// An alert list that doesn't come back leaves a malfunction unknown, so the run doesn't go on early.
    @Test func aRunMissingAnAlertListDoesNotSendEarly() async {
        let (phone, first) = await connected(.mobi())
        await first.shutdown()
        phone.mock.pump.malfunctionBitmap = 1 << 9
        phone.mock.pump.nextAnswers[MessageKey(MalfunctionStatusRequest.self)] = [.silent]
        let (model, result, _) = await launchedByARun(phone)
        #expect(result?.succeeded == false)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// A run on a connection just made again, with Control-IQ last read too long ago, reads it rather than giving up.
    @Test func aRunAfterALongTimeAwayReadsThePumpAgain() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        await phone.run(model, for: model.freshness.settingsStatusStaleAfter + 60, step: 30)
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(model) { model.pump.link == .connected })
        #expect(model.controlIQActivitiesClosed == .notRead)
        let result = await run(.exercise, on: true, phone, model)
        #expect(result.succeeded)
        #expect(phone.mock.pump.modesSet == [3])
        await model.shutdown()
    }

    @Test func exerciseStartsAndStops() async {
        let (phone, model) = await connected(.mobi())
        #expect(!model.controlIQShortcutWaits)
        var result = await run(.exercise, on: true, phone, model)
        #expect(result == ControlIQActivityResult(succeeded: true, message: "Exercise started."))
        #expect(phone.mock.pump.modesSet == [3])
        #expect(await phone.until(model) { logged("Control-IQ Exercise on", model) })

        result = await run(.exercise, on: false, phone, model)
        #expect(result == ControlIQActivityResult(succeeded: true, message: "Exercise stopped."))
        #expect(phone.mock.pump.modesSet == [3, 4])
        #expect(await phone.until(model) { logged("Control-IQ Exercise off", model) })
        // What went as asked posts no notice: the logbook and the spoken answer say it.
        #expect(await notices(phone).isEmpty)
        await model.shutdown()
    }

    /// Sleep already on, by the pump's report: nothing is sent, and the run says so in the logbook, with no notice.
    @Test func anActivityAlreadyOnIsNotSentAgain() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 1 }
        _ = await phone.until(model) { model.controlIQSwitchIsOn(.sleep) }
        let result = await run(.sleep, on: true, phone, model)
        #expect(result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(await phone.until(model) { logged("Control-IQ Sleep already on", model) })
        #expect(await notices(phone).isEmpty)
        await model.shutdown()
    }

    /// A sleep schedule started Sleep after the last timed read: the run reads Control-IQ first, so its stop goes.
    @Test func aStopReadsThePumpFirst() async {
        let (phone, model) = await connected(.mobi())
        _ = await phone.until(model) { model.pump.controlIQ?.value.activity == .normal }
        phone.mock.pump.controlIQUserMode = 1
        let result = await run(.sleep, on: false, phone, model)
        #expect(result.succeeded)
        #expect(phone.mock.pump.modesSet == [2])
        await model.shutdown()
    }

    /// And one that ended Sleep since: the stop finds nothing to do and sends nothing.
    @Test func aStopOfWhatEndedSendsNothing() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 1 }
        _ = await phone.until(model) { model.controlIQSwitchIsOn(.sleep) }
        phone.mock.pump.controlIQUserMode = 0
        let result = await run(.sleep, on: false, phone, model)
        #expect(result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// Off until the user turns on Focus and Shortcuts in faBolus: nothing is sent, and the run says why at once.
    @Test func nothingRunsUntilTurnedOnInFaBolus() async {
        let (phone, model) = await connected(.mobi(), automation: false)
        #expect(!model.controlIQShortcutWaits)
        let result = await run(.exercise, on: true, phone, model)
        let said = "Nothing was sent: “Start Exercise or Sleep” is off in faBolus’s Settings › Focus & Shortcuts."
        #expect(result == ControlIQActivityResult(succeeded: false, message: said))
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// The phone read-only stops it, as it stops a tap; the notice says why.
    @Test func readOnlyStopsIt() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        await phone.settle(model)
        let result = await run(.sleep, on: true, phone, model)
        let said = "Nothing was sent: faBolus is view only on this phone."
        #expect(result == ControlIQActivityResult(succeeded: false, message: said))
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(await phone.until(model) { await notices(phone).last == "Control-IQ Sleep not started" })
        await model.shutdown()
    }

    /// With Control-IQ off nothing is sent, and nothing is kept to send later, unlike a Focus.
    @Test func aClosedSwitchSendsNothingNowOrLater() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQEnabled = false }
        let result = await run(.exercise, on: true, phone, model)
        #expect(result == ControlIQActivityResult(succeeded: false, message: "Nothing was sent: Control-IQ is off."))
        phone.mock.pump.controlIQEnabled = true
        await phone.run(model, for: 60)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    @Test func aRefusalIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.setModesStatus = 1 }
        let result = await run(.sleep, on: true, phone, model)
        #expect(result == ControlIQActivityResult(succeeded: false, message: "Sleep didn't start."))
        #expect(await phone.until(model) { await notices(phone).last == "Control-IQ Sleep not started" })
        await model.shutdown()
    }

    /// A Sleep a Shortcut started is the user's: a Focus ending later leaves it on.
    @Test func aFocusEndingLeavesAShortcutsSleepAlone() async {
        let (phone, model) = await connected(.mobi())
        _ = await run(.sleep, on: true, phone, model)
        var focus = NightFocus.saved(phone.settings)
        focus.controlIQSleep = true
        focus.save(phone.settings)
        await phone.settle(model)
        await phone.run(model, for: 5)
        focus.controlIQSleep = false
        focus.save(phone.settings)
        await phone.settle(model)
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.modesSet == [1])
        #expect(model.controlIQSwitchIsOn(.sleep))
        await model.shutdown()
    }

    /// A short real pause between the model's looks at the pump; `driving` moves the pump's clock meanwhile.
    static let briefly: @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .milliseconds(10))
    }

    /// A run while the link is on its way back waits for it, then sends once.
    @Test func aRunWaitsForThePumpComingBack() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        let start = model.now
        var cameBack = false
        var result = ControlIQActivityResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.runControlIQShortcut(.exercise, on: true) { duration in
                if !cameBack, model.now.timeIntervalSince(start) >= 5 {
                    cameBack = true
                    phone.mock.transport.pumpComesBack()
                }
                try await Self.briefly(duration)
            }
        }
        #expect(result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).count == 1)
        await model.shutdown()
    }

    /// A pump that doesn't come back within the wait: nothing is sent then, and nothing later.
    @Test func aRunGivesUpOnAPumpThatStaysAway() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        var result = ControlIQActivityResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.runControlIQShortcut(.exercise, on: true, sleep: Self.briefly)
        }
        let said = "Nothing was sent: faBolus isn't connected to the pump."
        #expect(result == ControlIQActivityResult(succeeded: false, message: said))
        phone.mock.transport.pumpComesBack()
        await phone.run(model, for: 60)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// A run whose wait outlasts its minute sends nothing, though the pump is back by then.
    @Test func aRunTooOldByThenSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        var result = ControlIQActivityResult(succeeded: false, message: "")
        await phone.driving(model) {
            result = await model.runControlIQShortcut(.exercise, on: true) { _ in
                phone.mock.transport.pumpComesBack()
                await phone.run(model, for: AppModel.controlIQShortcutSendBy + 10)
            }
        }
        #expect(!result.succeeded)
        #expect(result.message.hasPrefix("Nothing was sent: the pump wasn't ready within a minute"))
        await phone.run(model, for: 30)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// Starts a run and calls `then` the moment the pump is asked `Request`, before its answer is back.
    func runInterrupted<Request: Message>(
        at request: Request.Type, _ phone: Phone, _ model: AppModel, _ then: @MainActor () -> Void
    ) async -> ControlIQActivityResult? {
        let asked = phone.mock.pump.arrivals(of: request).count
        var result: ControlIQActivityResult?
        // The answer waits for the clock, which only `then` and what follows it move. One that came at once could be
        // acted on before this saw the request.
        phone.mock.pump.nextAnswers[MessageKey(request)] = [.late(seconds: 1)]
        Task { @MainActor in result = await model.runControlIQShortcut(.exercise, on: true) }
        for _ in 0..<100_000 where phone.mock.pump.arrivals(of: request).count == asked { await Task.yield() }
        #expect(phone.mock.pump.arrivals(of: request).count > asked && result == nil)
        then()
        for _ in 0..<60 where result == nil { await phone.run(model, for: 1) }
        return result
    }

    /// One whose minute runs out after its checks, while the pump's clock is read for the write, sends nothing either:
    /// it is asked again just before the write goes.
    @Test func aRunThatTurnsTooOldBeforeItsWriteSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        let result = await runInterrupted(at: TimeSinceResetRequest.self, phone, model) {
            phone.mock.clock.advance(by: AppModel.controlIQShortcutSendBy + 1)
        }
        #expect(result?.message.hasPrefix("Nothing was sent: the pump wasn't ready within a minute") == true)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// Starts a run whose reads are slow, so its write is ready 52 s in and waits behind a routine read the pump takes
    /// 25 s over: its minute runs out in the queue. `then` is called once that read is out.
    func runWaitingItsTurn(
        _ phone: Phone, _ model: AppModel, _ then: @MainActor (Task<ControlIQActivityResult, Never>) -> Void
    ) async -> ControlIQActivityResult? {
        let pump = phone.mock.pump
        pump.nextAnswers[MessageKey(ControlIQInfoV2Request.self)] = [.late(seconds: 50)]
        var result: ControlIQActivityResult?
        let run = Task { @MainActor in
            let ended = await model.runControlIQShortcut(.exercise, on: true)
            result = ended
            return ended
        }
        await phone.run(model, for: 49)
        pump.answers[MessageKey(TimeSinceResetRequest.self)] = .late(seconds: 2)
        pump.nextAnswers[MessageKey(CurrentBatteryV2Request.self)] = [.late(seconds: 25)]
        let clockReads = pump.arrivals(of: TimeSinceResetRequest.self).count
        #expect(await phone.until(model) { pump.arrivals(of: TimeSinceResetRequest.self).count > clockReads })
        let batteryReads = pump.arrivals(of: CurrentBatteryV2Request.self).count
        await model.session.enqueue([CurrentBatteryV2Request()], priority: .alerts)
        #expect(await phone.until(model) { pump.arrivals(of: CurrentBatteryV2Request.self).count > batteryReads })
        #expect(pump.arrivals(of: SetModesRequest.self).isEmpty && result == nil)
        then(run)
        for _ in 0..<60 where result == nil { await phone.run(model, for: 1) }
        return result
    }

    /// One whose minute runs out while its write waits behind another request sends nothing: it is asked again when
    /// the write's turn comes.
    @Test func aRunThatTurnsTooOldInTheQueueSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        let result = await runWaitingItsTurn(phone, model) { _ in }
        #expect(result?.message.hasPrefix("Nothing was sent: the pump wasn't ready within a minute") == true)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// One cancelled while its write waits there sends nothing either, and says it was stopped.
    @Test func aRunCancelledInTheQueueSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        let result = await runWaitingItsTurn(phone, model) { $0.cancel() }
        #expect(result?.message == "Nothing was sent: the run was stopped before it could send.")
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// A write held back after the run's checks passed (the phone turned read-only while Control-IQ was read) says what
    /// held it, never that the pump didn't start it.
    @Test func aWriteHeldBackSaysWhy() async {
        let (phone, model) = await connected(.mobi())
        let result = await runInterrupted(at: ControlIQInfoV2Request.self, phone, model) {
            model.settings.phoneReadOnly = true
        }
        #expect(result?.message == "Nothing was sent: faBolus is view only on this phone.")
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// The words name what the read just before the write showed, not an older report: a Sleep that had ended since
    /// isn't said to be off now.
    @Test func theWordsComeFromTheReadBeforeTheWrite() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 1 }
        #expect(await phone.until(model) { model.controlIQSwitchIsOn(.sleep) })
        phone.mock.pump.controlIQUserMode = 0
        let result = await run(.exercise, on: true, phone, model)
        #expect(result == ControlIQActivityResult(succeeded: true, message: "Exercise started."))
        await model.shutdown()
    }

    /// Two runs at once: the second waits for the first and its read after, then finds Sleep on and sends nothing.
    @Test func twoRunsAtOnceSendOnce() async {
        let (phone, model) = await connected(.mobi())
        var results: [ControlIQActivityResult] = []
        await phone.driving(model) {
            async let first = model.runControlIQShortcut(.sleep, on: true, sleep: Self.briefly)
            async let second = model.runControlIQShortcut(.sleep, on: true, sleep: Self.briefly)
            results = await [first, second]
        }
        #expect(phone.mock.pump.modesSet == [1])
        #expect(results.count == 2 && results.allSatisfy(\.succeeded))
        await model.shutdown()
    }

    /// A cancelled run (the user stopped the shortcut, or iOS ended it) sends nothing, and posts a notice: the two
    /// can't be told apart from inside the run, and one iOS ended went unseen.
    @Test func aCancelledRunSendsNothing() async {
        let (phone, model) = await connected(.mobi())
        let task = Task { await model.runControlIQShortcut(.sleep, on: true, sleep: Self.briefly) }
        task.cancel()
        let result = await phone.value(of: task)
        #expect(result?.succeeded == false)
        #expect(result?.message == "Nothing was sent: the run was stopped before it could send.")
        #expect(await phone.until(model) { await notices(phone).last == "Control-IQ Sleep not started" })
        #expect(await phone.until(model) { logged("Control-IQ Sleep not started", model) })
        await phone.run(model, for: 30)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        await model.shutdown()
    }

    /// What a Shortcut started carries the activity mark with its wand on the dashboard and in the snapshot the
    /// Live Activity draws, until the pump reports it ended.
    @Test func whatAShortcutStartedIsMarked() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.controlIQRunning == nil && model.controlIQAutomated == nil)
        _ = await run(.exercise, on: true, phone, model)
        #expect(await phone.until(model) { model.controlIQAutomated == .exercise })
        #expect(model.controlIQRunning == .exercise)
        #expect(model.statusSnapshot.controlIQAutomated == .exercise)
        #expect(model.statusSnapshot.controlIQActivityIfFresh(asOf: model.now) == .exercise)
        // Ended on the pump (by hand, say): the next report takes the mark away.
        phone.mock.pump.controlIQUserMode = 0
        await phone.run(model, for: 11 * 60, step: 30)
        #expect(model.controlIQRunning == nil && model.controlIQAutomated == nil)
        #expect(model.statusSnapshot.controlIQActivityIfFresh(asOf: model.now) == nil)
        #expect(model.controlIQShortcutStarted == nil)
        await model.shutdown()
    }

    /// The pump out of reach for hours after a Shortcut started Sleep: a Sleep it reports on coming back may be another
    /// one (a schedule's), so it gets the plain mark. While the pump keeps reporting it, the wand stays.
    @Test func aSleepFoundOnLongAfterIsNotTheShortcuts() async {
        let (phone, model) = await connected(.mobi())
        _ = await run(.sleep, on: true, phone, model)
        await phone.run(model, for: AppModel.controlIQShortcutUnseen + 15 * 60, step: 30)
        #expect(model.controlIQAutomated == .sleep)
        phone.mock.transport.pumpWalksAway()
        #expect(await phone.until(model) { model.pump.link != .connected })
        await phone.run(model, for: AppModel.controlIQShortcutUnseen + 15 * 60, step: 60)
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(model) { model.controlIQRunning == .sleep })
        #expect(model.controlIQAutomated == nil && model.controlIQShortcutStarted == nil)
        await model.shutdown()
    }

    /// One started by hand carries the plain mark, with no wand.
    @Test func aTappedStartIsMarkedWithoutTheWand() async {
        let (phone, model) = await connected(.mobi())
        var result = ControlIQActivityResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.setControlIQActivity(.sleep, on: true) }
        #expect(result.succeeded)
        #expect(await phone.until(model) { model.controlIQRunning == .sleep })
        #expect(model.controlIQAutomated == nil)
        #expect(model.statusSnapshot.controlIQActivityIfFresh(asOf: model.now) == .sleep)
        #expect(model.statusSnapshot.controlIQAutomatedIfFresh(asOf: model.now) == nil)
        await model.shutdown()
    }

    /// One the pump reports that faBolus didn't start (a sleep schedule's, say) is marked too, until its read is
    /// stale: a stale read is never shown as current.
    @Test func anActivityFaBolusDidntStartIsMarkedWhileItsReadIsFresh() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQUserMode = 1 }
        #expect(await phone.until(model) { model.controlIQRunning == .sleep })
        #expect(model.controlIQAutomated == nil)
        #expect(model.statusSnapshot.controlIQActivityIfFresh(asOf: model.now) == .sleep)
        let stale = model.now.addingTimeInterval(model.freshness.settingsStatusStaleAfter + 60)
        #expect(model.statusSnapshot.controlIQActivityIfFresh(asOf: stale) == nil)
        await model.shutdown()
    }

    @Test func aTslimGetsNothing() async {
        let (phone, model) = await connected(.tslimX2())
        let result = await run(.sleep, on: true, phone, model)
        #expect(result == ControlIQActivityResult(succeeded: false, message: ControlIQShortcutCopy.notOffered))
        await phone.run(model, for: 5)
        #expect(phone.mock.pump.arrivals(of: SetModesRequest.self).isEmpty)
        #expect(await notices(phone).isEmpty)
        #expect(model.controlIQAutomated == nil && model.statusSnapshot.controlIQAutomated == nil)
        #expect(model.controlIQRunning == nil)
        await model.shutdown()
    }

    /// A t:slim's Sleep, started on its own screen, gets the plain mark in the snapshot the Live Activity draws while
    /// its read is fresh; its dashboard has no mark, and nothing gets the wand.
    @Test func aTslimsSleepIsMarkedOnlyInTheLiveActivity() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(model.statusSnapshot.controlIQActivityIfFresh(asOf: model.now) == nil)
        // Started on the pump's own screen: the next 10-minute read brings it.
        phone.mock.pump.controlIQUserMode = 1
        await phone.run(model, for: 11 * 60, step: 30)
        #expect(model.pump.controlIQ?.value.activity == .sleep)
        #expect(model.statusSnapshot.controlIQActivityIfFresh(asOf: model.now) == .sleep)
        #expect(model.statusSnapshot.controlIQAutomatedIfFresh(asOf: model.now) == nil)
        #expect(model.controlIQRunning == nil && model.controlIQAutomated == nil)
        let stale = model.now.addingTimeInterval(model.freshness.settingsStatusStaleAfter + 60)
        #expect(model.statusSnapshot.controlIQActivityIfFresh(asOf: stale) == nil)
        await model.shutdown()
    }
}
