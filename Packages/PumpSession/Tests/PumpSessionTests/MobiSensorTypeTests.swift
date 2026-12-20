import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// A Mobi's sensor type set from the phone, as Tandem's Mobi app's Select Sensor screen sets it: one byte, taken
/// only on a status-0 reply whose acknowledgement is 0 too, and the CGM status read again after. A t:slim is sent
/// none.
@MainActor
@Suite struct MobiSensorTypeTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.cgmSessionState = 0
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func set(_ rig: Rig, _ choice: CGMSensorChoice) async -> CGMSensorTypeChange? {
        let session = rig.session
        return await rig.run(upTo: 30) { await session.setCGMSensorType(choice) }
    }

    /// The byte is Tandem's id (1 G6, 3 G7), and the pump's sensor is read back from the CGM status and returned
    /// with the result.
    @Test func aSensorTypeIsSetAndReadBack() async {
        let rig = await heldRig { $0.cgmSensorType = 1 }
        let before = rig.pump.arrivals(of: CgmStatusV2Request.self).count
        #expect(
            await set(rig, .g7)
                == CGMSensorTypeChange(
                    outcome: .accepted, after: CGMSensorReadBack(sensor: .g7, sessionRunning: false)))
        #expect(rig.pump.arrivals(of: SetSensorTypeRequest.self).map(\.cargo) == [[3]])
        #expect(rig.pump.sensorTypesSet == [3])
        #expect(rig.pump.arrivals(of: CgmStatusV2Request.self).count > before)
        #expect(await rig.session.state.cgmSession?.value.sensor == .g7)
        #expect(
            await set(rig, .g6)
                == CGMSensorTypeChange(
                    outcome: .accepted, after: CGMSensorReadBack(sensor: .g6, sessionRunning: false)))
        #expect(rig.pump.sensorTypesSet == [3, 1])
    }

    /// A status-0 reply whose acknowledgement isn't 0 is a refusal with its reason: Tandem's app shows the same
    /// codes as errors. The read after still says what the pump has.
    @Test(arguments: [
        (UInt8(2), CGMSensorTypeRefusal.invalidType), (3, .malfunction), (4, .missingSupportPackage),
        (5, .invalidScreenState), (6, .unknown)
    ])
    func theAcknowledgementRefusesIt(_ code: UInt8, _ reason: CGMSensorTypeRefusal) async {
        let rig = await heldRig { $0.sensorTypeAcknowledgement = code }
        let change = await set(rig, .g7)
        #expect(change?.outcome == .refused && change?.refusal == reason)
        #expect(change?.after == CGMSensorReadBack(sensor: .g6, sessionRunning: false))
        #expect(rig.pump.sensorTypesSet.isEmpty)
    }

    /// A refused status is a refusal; the reply's acknowledgement still names why, as Tandem's app reads it.
    @Test func aRefusedStatusIsRefused() async {
        let rig = await heldRig {
            $0.cgmWriteStatus = 1
            $0.sensorTypeAcknowledgement = 2
        }
        let change = await set(rig, .g6)
        #expect(change?.outcome == .refused && change?.refusal == .invalidType)
    }

    /// An empty reply never counts as taken: TandemKit fails it closed, so it ends refused or unconfirmed, with no
    /// reason given.
    @Test func anEmptyReplyIsntTaken() async {
        let rig = await heldRig { $0.sensorTypeEmptyReply = true }
        let change = await set(rig, .g7)
        #expect(change?.outcome == .refused || change?.outcome == .unconfirmed)
        #expect(change?.refusal == nil)
        #expect(change?.after?.sensor == .g6)
        #expect(rig.pump.sensorTypesSet.isEmpty)
    }

    /// Nothing is sent while a bolus is followed: the pump's CGM feeds Control-IQ. The G7 code read isn't sent
    /// either: it once drew a dropped link, which mid-bolus would leave the bolus's outcome unknown.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = await heldRig { $0.storedG7PairingCode = "1234" }
        let dose = ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        guard case .started = await rig.session.deliver(dose) else {
            Issue.record("the extended bolus must start")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        #expect(await set(rig, .g7) == CGMSensorTypeChange(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
        let session = rig.session
        let codeReads = rig.pump.arrivals(of: GetG6TransmitterHardwareInfoRequest.self).count
        #expect(await rig.run(upTo: 30) { await session.readStoredG7PairingCode() } == .some(nil))
        #expect(rig.pump.arrivals(of: GetG6TransmitterHardwareInfoRequest.self).count == codeReads)
    }

    /// A second write isn't sent while one is out with its read after.
    @Test func aSecondWriteWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        let session = rig.session
        let results = await rig.run(upTo: 60) {
            async let a = session.setCGMSensorType(.g7)
            async let b = session.setCGMSensorType(.g6)
            return await [a.outcome, b.outcome]
        }
        #expect(results?.contains(.accepted) == true && results?.contains(.notSent) == true)
        #expect(rig.pump.arrivals(of: SetSensorTypeRequest.self).count == 1)
    }

    /// Not sent while the pump reports a session running: Tandem's app never opens the screen then.
    @Test func notWhileASessionRuns() async {
        let rig = await heldRig { $0.cgmSessionState = 2 }
        await rig.run(for: 20, step: 2)
        #expect(await rig.session.state.cgmSessionActive?.value == true)
        #expect(await set(rig, .g6) == CGMSensorTypeChange(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
    }

    /// Not sent while a start is pending, which counts as running as Tandem's Mobi app counts it, nor while the
    /// pump calls the session's state unknown: the read made just before says so, whatever the app last saw.
    @Test(arguments: [UInt8(1), 4])
    func notWhileAStartIsPendingOrTheStateIsUnknown(_ state: UInt8) async {
        let rig = await heldRig { $0.cgmSessionState = state }
        #expect(await set(rig, .g6) == CGMSensorTypeChange(outcome: .notSent))
        #expect(rig.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
    }

    /// A stopping session counts as stopped, as Tandem's Mobi app counts it.
    @Test func aStoppingSessionCountsAsStopped() async {
        let rig = await heldRig { $0.cgmSessionState = 3 }
        #expect(await set(rig, .g7)?.outcome == .accepted)
        #expect(rig.pump.sensorTypesSet == [3])
    }

    /// The cards come from the Dexcom feature set (index 4), read as Tandem's Mobi app reads it.
    @Test(arguments: [(0x06, [.g6, .g7]), (0x04, [.g7]), (0x02, [.g6]), (0x01, [])] as [(UInt32, [CGMSensorChoice])])
    func theDexcomFeatureSetPicksTheCards(_ bits: UInt32, _ choices: [CGMSensorChoice]) async {
        let rig = await heldRig { $0.dexcomFeatures = bits }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.readDexcomSensorChoices() } == .some(choices))
        #expect(rig.pump.arrivals(of: PumpFeaturesV2Request.self).last?.cargo == [4])
    }

    /// A feature set read that doesn't come back says nothing, so no card is offered.
    @Test func noFeatureSetReplyOffersNoCards() async {
        let rig = await heldRig { $0.answers[MessageKey(PumpFeaturesV2Request.self)] = .error(code: 6, drops: false) }
        let session = rig.session
        #expect(await rig.run(upTo: 300) { await session.readDexcomSensorChoices() } == .some(nil))
    }

    /// The G7 code the pump holds comes from its CGM info read (op 196); none held, a code Tandem's app wouldn't
    /// take, or a read that fails is no code.
    @Test func theStoredG7CodeIsRead() async {
        let rig = await heldRig { $0.storedG7PairingCode = "1234" }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.readStoredG7PairingCode() } == .some("1234"))
        rig.pump.storedG7PairingCode = nil
        #expect(await rig.run(upTo: 30) { await session.readStoredG7PairingCode() } == .some(nil))
        rig.pump.storedG7PairingCode = "12"
        #expect(await rig.run(upTo: 30) { await session.readStoredG7PairingCode() } == .some(nil))
    }

    @Test func aFailedCodeReadIsNoCode() async {
        let rig = await heldRig {
            $0.storedG7PairingCode = "1234"
            $0.answers[MessageKey(GetG6TransmitterHardwareInfoRequest.self)] = .error(code: 6, drops: false)
        }
        let session = rig.session
        #expect(await rig.run(upTo: 300) { await session.readStoredG7PairingCode() } == .some(nil))
    }

    /// Rejoin sends the code the pump holds, read again just before, and only the one the user was shown.
    @Test func rejoinSendsTheStoredCode() async {
        let rig = await heldRig {
            $0.cgmSensorType = 3
            $0.storedG7PairingCode = "1234"
        }
        let session = rig.session
        #expect(await rig.run(upTo: 60) { await session.rejoinG7(shownCode: "5678") } == .notSent)
        #expect(rig.pump.arrivals(of: SetDexcomG7PairingCodeRequest.self).isEmpty)
        #expect(await rig.run(upTo: 60) { await session.rejoinG7(shownCode: "1234") } == .accepted)
        #expect(rig.pump.g7PairingCodes == [1234])
    }

    /// Not while a session runs or its start is pending, whatever code the pump holds.
    @Test(arguments: [UInt8(1), 2])
    func noRejoinWhileASessionRuns(_ state: UInt8) async {
        let rig = await heldRig {
            $0.cgmSensorType = 3
            $0.cgmSessionState = state
            $0.storedG7PairingCode = "1234"
        }
        let session = rig.session
        #expect(await rig.run(upTo: 60) { await session.rejoinG7(shownCode: "1234") } == .notSent)
        #expect(rig.pump.arrivals(of: SetDexcomG7PairingCodeRequest.self).isEmpty)
    }

    /// A t:slim's sensor type is set on the pump: faBolus sends it none.
    @Test func aTslimIsSentNone() async {
        let rig = await heldRig(.tslim)
        #expect(await set(rig, .g6) == CGMSensorTypeChange(outcome: .notSent))
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.readDexcomSensorChoices() } == .some(nil))
        #expect(await rig.run(upTo: 30) { await session.readStoredG7PairingCode() } == .some(nil))
        #expect(rig.pump.arrivals(of: GetG6TransmitterHardwareInfoRequest.self).isEmpty)
        #expect(
            rig.pump.arrivals.allSatisfy {
                $0.opCode != SetSensorTypeRequest.props.opCode || $0.characteristic != .control
            })
    }
}
