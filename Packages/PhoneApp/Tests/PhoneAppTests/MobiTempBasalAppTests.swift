import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A temp rate from the phone, through the app: offered on a pump with no screen beside the Actions tab, planned
/// over the active profile, sent through the policy, and stopped. A t:slim is offered none.
@MainActor
@Suite struct MobiTempBasalAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        _ = await phone.until(model) { model.pump.profile != nil }
        return (phone, model)
    }

    @Test func aMobiOffersTheActionsTabAndATempRate() async {
        let (_, model) = await connected(.mobi())
        #expect(model.offersActionsTab && model.offersTempBasal && model.canOpenTempBasal)
    }

    /// The scripted profile is one 0.8 U/hr segment: 10 % would be 0.08 U/hr, under the 0.1 U/hr floor faBolus keeps
    /// after Tandem's app, so the plan raises it; 100 % can't start.
    @Test func thePlanKeepsThePercentInsideThePumpsRates() async {
        let (_, model) = await connected(.mobi())
        let low = model.tempBasalPlan(percent: 10, minutes: 60)
        #expect(low.percent == 13 && low.adjustment == .raisedToLowest && low.canStart)
        #expect(low.stretches.first?.basalUnitsPerHour == 0.8)
        #expect(!model.tempBasalPlan(percent: 100, minutes: 60).canStart)
        let zero = model.tempBasalPlan(percent: 0, minutes: 60)
        #expect(zero.note == TempBasalCopy.zero && zero.canStart)
    }

    @Test func startAndStop() async {
        let (phone, model) = await connected(.mobi())
        var result = TempBasalResult(outcome: .notSent, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(
            result == TempBasalResult(outcome: .accepted, message: TempBasalCopy.started(percent: 50, minutes: 30)))
        #expect(await phone.until(model) { model.runningTempRate?.percent == 50 })
        await phone.driving(model) { result = await model.stopTempBasal() }
        #expect(result.succeeded && result.message == TempBasalCopy.stopped)
        #expect(await phone.until(model) { model.runningTempRate == nil })
    }

    /// A percent the plan would change isn't sent as it is: the screen shows the change first.
    @Test func aPercentThePlanChangesIsNotSent() async {
        let (phone, model) = await connected(.mobi())
        var result = TempBasalResult(outcome: .accepted, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 10, minutes: 30) }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
    }

    @Test func thePumpsReasonIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.tempRateResult = 2 }
        var result = TempBasalResult(outcome: .accepted, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(result == TempBasalResult(outcome: .refused, message: TempBasalCopy.notStarted(.pumpCannotStartNow)))
    }

    /// After a link loss longer than the status window, the last temp rate shows marked as old, never as
    /// current, and nothing can be started or ended; the basal limit is old too, so the plan won't start.
    @Test func aTempRateNotReadLatelyIsShownOldAndClosed() async {
        let (phone, model) = await connected(.mobi()) { $0.tempRatePercent = 150 }
        #expect(await phone.until(model) { model.runningTempRate?.percent == 150 })
        // Time passes with nothing read, as on a long link loss.
        phone.mock.clock.advance(
            by: max(model.freshness.pumpStatusStaleAfter, model.freshness.settingsStatusStaleAfter) + 60)
        guard case .unknown(let last) = model.tempRateState else {
            Issue.record("expected an unknown temp rate, got \(model.tempRateState)")
            return
        }
        #expect(last?.percent == 150)
        #expect(model.runningTempRate == nil && !model.canStartTempBasal && !model.canStopTempBasal)
        let plan = model.tempBasalPlan(percent: 50, minutes: 30)
        #expect(!plan.canStart && plan.note == TempBasalCopy.limitNotRead)
    }

    /// Fresh flags keep showing a temp rate whose percent the pump has stopped answering with: it shows marked as
    /// old and can still be ended (the app is the only way to end it), never started, and End reaches the pump.
    @Test func aTempRateWhoseRateIsntReadCanStillBeEnded() async {
        let (phone, model) = await connected(.mobi()) {
            $0.tempRatePercent = 150
            $0.tempRateDurationSeconds = 8 * 3600
        }
        #expect(await phone.until(model) { model.runningTempRate?.percent == 150 })
        phone.mock.pump.answers[MessageKey(TempRateStatusRequest.self)] = .silent
        await phone.run(model, for: model.freshness.pumpStatusStaleAfter + 120, step: 5)
        guard case .runningRateNotRead(let last) = model.tempRateState else {
            Issue.record("expected a temp rate whose rate isn't read, got \(model.tempRateState)")
            return
        }
        #expect(last?.percent == 150)
        #expect(model.canOpenTempBasal && model.canStopTempBasal && !model.canStartTempBasal)
        var result = TempBasalResult(outcome: .notSent, message: "")
        await phone.driving(model) { result = await model.stopTempBasal() }
        #expect(result.outcome == .accepted)
        #expect(phone.mock.pump.tempRatesStopped == 1)
        #expect(await phone.until(model) { model.tempRateState == .none })
    }

    /// A start the pump took holds Start closed until a read after it shows the temp rate; a refusal holds
    /// nothing.
    @Test func aTakenStartHoldsStartUntilARead() async {
        let (phone, model) = await connected(.mobi())
        var result = TempBasalResult(outcome: .notSent, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(result.outcome == .accepted)
        #expect(await phone.until(model) { model.tempBasalWriteSettled && model.runningTempRate?.percent == 50 })
        // A second start while one runs isn't offered, and isn't sent.
        #expect(!model.canStartTempBasal)
        await phone.driving(model) { result = await model.startTempBasal(percent: 60, minutes: 30) }
        #expect(result.outcome == .notSent)
        #expect(phone.mock.pump.arrivals(of: SetTempRateRequest.self).count == 1)
    }

    /// Until a read after a taken start comes in, Start and End stay closed, saying why; the read lifts the hold
    /// and drops it.
    @Test func aTakenStartHoldsBothUntilAReadAfterIt() async {
        let (phone, model) = await connected(.mobi())
        // The basal's flags go unanswered, so no read after the start comes in until they are answered again.
        phone.mock.pump.answers[MessageKey(CurrentBasalStatusRequest.self)] = .silent
        var result = TempBasalResult(outcome: .notSent, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 60) }
        #expect(result.outcome == .accepted)
        #expect(model.tempBasalWrite?.answered == true && !model.tempBasalWriteSettled)
        #expect(model.tempBasalWriteClosed == TempBasalCopy.waitingForPump)
        #expect(!model.canStartTempBasal && !model.canStopTempBasal)
        phone.mock.pump.answers[MessageKey(CurrentBasalStatusRequest.self)] = nil
        // The next status read, at most one status interval away.
        await phone.run(model, for: 5 * 60, step: 5)
        #expect(model.runningTempRate?.percent == 50)
        #expect(model.tempBasalWrite == nil && model.canStopTempBasal)
    }

    /// A start whose answer a link drop took is unconfirmed, holds the next write, and the reads after the
    /// reconnect show what the pump did and lift the hold.
    @Test func aStartLostToADropHoldsUntilTheReadsAfterTheReconnect() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.nextAnswers[MessageKey(SetTempRateRequest.self)] = [.drop(acted: true)]
        // The basal's flags go unanswered across the reconnect, so nothing settles the write until they are again.
        phone.mock.pump.answers[MessageKey(CurrentBasalStatusRequest.self)] = .silent
        var result = TempBasalResult(outcome: .notSent, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 60) }
        #expect(result == TempBasalResult(outcome: .unconfirmed, message: TempBasalCopy.unconfirmed))
        #expect(model.tempBasalWrite?.answered == true && !model.tempBasalWriteSettled)
        #expect(model.tempBasalWriteClosed == TempBasalCopy.waitingForPump)
        #expect(!model.canStartTempBasal && !model.canStopTempBasal)
        phone.mock.pump.answers[MessageKey(CurrentBasalStatusRequest.self)] = nil
        #expect(await phone.until(model) { model.pump.link == .connected && model.runningTempRate?.percent == 50 })
        #expect(model.tempBasalWrite == nil && model.canStopTempBasal)
    }

    /// While an extended bolus's later part runs, neither write is offered or sent, and the screen says why.
    @Test func aBolusHoldsBoth() async {
        let (phone, model) = await connected(.mobi()) {
            $0.tempRatePercent = 150
            $0.tempRateDurationSeconds = 8 * 3600
        }
        let flow = BolusFlow(model: model)
        flow.mode = .units
        flow.unitsTyped("2")
        await phone.driving(model) { await flow.confirm() }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        #expect(phone.mock.pump.activeExtended != nil)
        #expect(model.tempBasalWriteClosed == TempBasalCopy.bolusGoing)
        #expect(!model.canStartTempBasal && !model.canStopTempBasal)
        var result = TempBasalResult(outcome: .accepted, message: "")
        await phone.driving(model) { result = await model.stopTempBasal() }
        #expect(result == TempBasalResult(outcome: .notSent, message: TempBasalCopy.bolusGoing))
        #expect(phone.mock.pump.arrivals(of: StopTempRateRequest.self).isEmpty)
    }

    @Test func aRefusedStartHoldsNothing() async {
        let (phone, model) = await connected(.mobi()) { $0.tempRateWriteStatus = 1 }
        var result = TempBasalResult(outcome: .accepted, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(result.outcome == .refused)
        #expect(model.tempBasalWrite == nil && model.canStartTempBasal)
    }

    /// Insulin stopped after the screen opened: Start is checked again on the state as it is, and isn't sent.
    @Test func startIsCheckedAgainWhenPressed() async {
        let (phone, model) = await connected(.mobi())
        await phone.driving(model) { _ = await model.stopInsulin() }
        #expect(await phone.until(model) { model.insulinStopped })
        var result = TempBasalResult(outcome: .accepted, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(result.outcome == .notSent)
        #expect(phone.mock.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
    }

    /// Read-only mode closes both, and says so, rather than letting a press read as the pump refusing it.
    @Test func readOnlyStopsBoth() async {
        let (phone, model) = await connected(.mobi()) { $0.tempRatePercent = 150 }
        model.settings.phoneReadOnly = true
        let readOnly = AccessPolicy.DenialReason.phoneReadOnly.userMessage
        #expect(model.tempBasalWriteClosed == readOnly && !model.canStopTempBasal)
        var result = TempBasalResult(outcome: .accepted, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(!result.succeeded && result.message == readOnly)
        await phone.driving(model) { result = await model.stopTempBasal() }
        #expect(!result.succeeded && result.message == readOnly)
        #expect(phone.mock.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: StopTempRateRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersActionsTab && !model.offersTempBasal && !model.canOpenTempBasal)
        await phone.driving(model) { _ = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(phone.mock.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
    }
}
