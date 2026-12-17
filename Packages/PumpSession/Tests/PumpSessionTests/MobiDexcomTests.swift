import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// A Mobi's Dexcom sensor managed from the phone, as Tandem's Mobi app manages it: the G6 transmitter ID, a G6
/// session started with or without a code, a G7 paired with its code, a session stopped. A t:slim gets none of
/// these writes.
@MainActor
@Suite struct MobiDexcomTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    @Test func aG6TransmitterIDIsSetAndReadBack() async {
        let rig = await heldRig()
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.setG6TransmitterID("8abc12") } == .accepted)
        let sent = rig.pump.arrivals(of: SetG6TransmitterIdRequest.self).map { Array($0.cargo.prefix(16)) }
        #expect(sent == [Array("8ABC12".utf8) + [UInt8](repeating: 0, count: 10)])
        await rig.run(for: 20, step: 2)
        #expect(await rig.session.state.cgmHardwareInfo?.value == "8ABC12")
    }

    /// An ID Tandem's app wouldn't take is never sent: not starting with 8, an I, O, V or Z, or not 6 long.
    @Test func anInvalidTransmitterIDIsNeverSent() async {
        let rig = await heldRig()
        let session = rig.session
        for id in ["7ABC12", "8ABO12", "8AB12", "8ABC123"] {
            #expect(await session.setG6TransmitterID(id) == .notSent, "\(id)")
        }
        #expect(rig.pump.arrivals(of: SetG6TransmitterIdRequest.self).isEmpty)
    }

    /// Start with a code, or none (0); stop.
    @Test func aG6SessionIsStartedAndStopped() async {
        let rig = await heldRig { $0.cgmSessionState = 0 }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.startG6Session(sensorCode: 9311) } == .accepted)
        #expect(await rig.run(upTo: 30) { await session.startG6Session(sensorCode: 0) } == .accepted)
        #expect(rig.pump.g6SensorCodes == [9311, 0])
        #expect(await rig.run(upTo: 30) { await session.stopCGMSession() } == .accepted)
        #expect(rig.pump.cgmSessionState == 0)
        #expect(rig.pump.arrivals(of: StopDexcomCGMSensorSessionRequest.self).map(\.cargo) == [[]])
    }

    /// A G7 is paired with its code; one the pump says is invalid, though its status is 0, is refused.
    @Test func aG7IsPairedOnlyWhenThePumpSaysSo() async {
        let rig = await heldRig()
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.joinG7(pairingCode: "1234") } == .accepted)
        #expect(rig.pump.g7PairingCodes == [1234])
        rig.pump.g7PairingStatus = 3
        #expect(await rig.run(upTo: 30) { await session.joinG7(pairingCode: "5678") } == .refused)
        // One of the codes Tandem's app refuses is never sent.
        #expect(await session.joinG7(pairingCode: "6666") == .notSent)
        #expect(rig.pump.arrivals(of: SetDexcomG7PairingCodeRequest.self).count == 2)
    }

    @Test func aRefusalIsRefused() async {
        let rig = await heldRig { $0.cgmWriteStatus = 1 }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.startG6Session(sensorCode: 0) } == .refused)
        #expect(await rig.run(upTo: 30) { await session.stopCGMSession() } == .refused)
    }

    /// A t:slim is sent none of them.
    @Test func aTslimGetsNoDexcomWrite() async {
        let rig = await heldRig(.tslim)
        let session = rig.session
        #expect(await session.setG6TransmitterID("8ABC12") == .notSent)
        #expect(await session.startG6Session(sensorCode: 0) == .notSent)
        #expect(await session.joinG7(pairingCode: "1234") == .notSent)
        #expect(await session.stopCGMSession() == .notSent)
        for type in [
            SetG6TransmitterIdRequest.self, StartDexcomG6SensorSessionRequest.self,
            StopDexcomCGMSensorSessionRequest.self, SetDexcomG7PairingCodeRequest.self
        ] as [any Message.Type] {
            #expect(rig.pump.arrivals.allSatisfy { $0.opCode != type.props.opCode || $0.characteristic != .control })
        }
    }
}
