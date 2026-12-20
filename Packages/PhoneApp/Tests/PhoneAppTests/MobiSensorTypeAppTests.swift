import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A Mobi's sensor type and pairing its running G7 again, through the app: offered while no session runs, sent
/// through the policy, worded in faBolus's words with where the screen goes next. A t:slim is offered neither.
@MainActor
@Suite struct MobiSensorTypeAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    func stopped(_ pump: ScriptedPump) {
        pump.cgmSessionState = 0
        pump.cgmSensorType = 1
    }

    @Test func aG6IsTakenAndTheScreenGoesBack() async {
        let (phone, model) = await connected(.mobi()) { stopped($0) }
        #expect(model.canChangeCGMSensorType)
        #expect(model.cgmSensorChoices.isEmpty)
        await phone.driving(model) { await model.refreshPumpSensorOptions() }
        #expect(model.cgmSensorChoices == [.g6, .g7])
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g6) }
        #expect(
            result
                == CGMSensorTypeResult(
                    succeeded: true, title: nil, message: CGMSensorTypeCopy.taken(.g6), next: .sensorControls))
        #expect(phone.mock.pump.sensorTypesSet == [1])
    }

    /// The cards follow the pump's Dexcom feature set: a pump that names only the G7 is offered only the G7.
    @Test func theCardsFollowThePumpsDexcomFeatures() async {
        let (phone, model) = await connected(.mobi()) {
            stopped($0)
            $0.dexcomFeatures = 0x04
        }
        await phone.driving(model) { await model.refreshPumpSensorOptions() }
        #expect(model.cgmSensorChoices == [.g7])
    }

    /// A G7 taken with no session running goes on to its pairing code, and the words name the pump's sensor.
    @Test func aG7GoesOnToPairing() async {
        let (phone, model) = await connected(.mobi()) { stopped($0) }
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g7) }
        #expect(result?.succeeded == true && result?.next == .pairG7)
        #expect(result?.message == CGMSensorTypeCopy.taken(.g7))
        #expect(await phone.until(model) { model.pumpCGMSensor == .g7 })
    }

    /// The words come from the write's answer and the read after it: a taken type with no read after isn't shown
    /// as done, and a write held back says whether TandemKit wouldn't build it or the session held it back.
    @Test func theWordsFollowTheAnswerAndTheReadAfter() {
        let running = CGMSensorReadBack(sensor: .g7, sessionRunning: true)
        #expect(
            AppModel.cgmSensorTypeResult(.g7, CGMSensorTypeChange(outcome: .accepted, after: running))
                == CGMSensorTypeResult(
                    succeeded: true, title: nil, message: CGMSensorTypeCopy.taken(.g7), next: .sensorControls))
        #expect(
            AppModel.cgmSensorTypeResult(.g7, CGMSensorTypeChange(outcome: .accepted))
                == CGMSensorTypeResult(
                    succeeded: false, title: nil, message: CGMSensorTypeCopy.unconfirmed, next: nil))
        #expect(
            AppModel.cgmSensorTypeResult(.g6, CGMSensorTypeChange(outcome: .notSent, notBuilt: true)).message
                == CGMSensorTypeCopy.notSentChoice)
        #expect(
            AppModel.cgmSensorTypeResult(.g6, CGMSensorTypeChange(outcome: .notSent)).message
                == CGMSensorTypeCopy.notSentBusy)
    }

    @Test func thePumpsReasonIsSaid() async {
        let (phone, model) = await connected(.mobi()) {
            stopped($0)
            $0.sensorTypeAcknowledgement = 3
        }
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g7) }
        #expect(
            result
                == CGMSensorTypeResult(
                    succeeded: false, title: CGMSensorTypeCopy.notChangedTitle,
                    message: CGMSensorTypeCopy.notChanged(.malfunction), next: nil))
    }

    /// Not offered or sent while a session runs, as Tandem's Mobi app opens the screen only then.
    @Test func notWhileASessionRuns() async {
        let (phone, model) = await connected(.mobi()) { $0.cgmSensorType = 1 }
        #expect(model.pumpCGMSessionRunning && !model.canChangeCGMSensorType)
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g7) }
        #expect(result?.succeeded == false)
        #expect(phone.mock.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
    }

    /// A pending start counts as running: Stop is offered, and Start, the sensor type and Rejoin aren't.
    @Test func aPendingStartCountsAsRunning() async {
        let (phone, model) = await connected(.mobi()) {
            $0.cgmSensorType = 3
            $0.cgmSessionState = 1
        }
        #expect(model.pumpCGMSessionRunning)
        #expect(model.canStopPumpCGMSession && !model.canStartPumpCGMSession)
        #expect(!model.canChangeCGMSensorType && !model.canRejoinG7)
        await phone.driving(model) { _ = await model.setCGMSensorType(.g6) }
        #expect(phone.mock.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
    }

    /// A state the pump calls unknown offers nothing.
    @Test func anUnknownStateOffersNothing() async {
        let (_, model) = await connected(.mobi()) {
            $0.cgmSensorType = 3
            $0.cgmSessionState = 4
        }
        #expect(model.pumpCGMSession == nil)
        #expect(!model.canChangeCGMSensorType && !model.canRejoinG7)
        #expect(!model.canStartPumpCGMSession && !model.canStopPumpCGMSession)
    }

    @Test func readOnlyStopsIt() async {
        let (phone, model) = await connected(.mobi()) { stopped($0) }
        model.settings.phoneReadOnly = true
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g6) }
        #expect(result?.succeeded == false)
        #expect(phone.mock.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
    }

    /// A running G7 is paired again from its own entry with the G7 pairing write.
    @Test func aRunningG7IsPairedAgain() async {
        let (phone, model) = await connected(.mobi()) { $0.cgmSensorType = 3 }
        #expect(model.canRejoinG7)
        var result: DexcomResult?
        await phone.driving(model) { result = await model.rejoinG7(code: "1234", verify: "1234") }
        #expect(result?.message == DexcomCopy.g7Paired)
        #expect(phone.mock.pump.g7PairingCodes == [1234])
    }

    /// Not for a G6, nor a G7 with no session running (its pairing is in the sensor's controls then).
    @Test func rejoiningNeedsARunningG7() async {
        let (phone, model) = await connected(.mobi()) {
            $0.cgmSensorType = 3
            $0.cgmSessionState = 0
        }
        #expect(!model.canRejoinG7)
        await phone.driving(model) { _ = await model.rejoinG7(code: "1234", verify: "1234") }
        #expect(phone.mock.pump.arrivals(of: SetDexcomG7PairingCodeRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNeither() async {
        let (phone, model) = await connected(.tslimX2()) { stopped($0) }
        #expect(!model.canChangeCGMSensorType && !model.canRejoinG7)
        await phone.driving(model) { await model.refreshPumpSensorOptions() }
        #expect(model.cgmSensorChoices.isEmpty)
        await phone.driving(model) { _ = await model.setCGMSensorType(.g6) }
        await phone.driving(model) { _ = await model.rejoinG7(code: "1234", verify: "1234") }
        #expect(phone.mock.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetDexcomG7PairingCodeRequest.self).isEmpty)
    }
}
