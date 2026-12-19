import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The pairing, connection and trust gates ask the capability value, not the model: a t:slim is trusted as
/// before, and this build trusts, pairs with and connects to no Mobi.
@MainActor
@Suite struct CapabilityGateTests {
    private static func pairing(_ model: faBolusCore.PumpModel, serial: UInt32? = 1693) -> StoredPairing {
        StoredPairing(
            peripheralID: ScriptedPump.peripheralID, model: model, scheme: .jpake, advertisedName: nil,
            trustedSerial: serial, pairedAt: Date(timeIntervalSince1970: 0))
    }

    private static func identity(
        _ model: TandemMessages.PumpModel?, serial: UInt32? = 1693, api: ApiVersion? = ApiVersion(major: 3, minor: 2)
    ) -> TandemLink.PumpIdentity {
        TandemLink.PumpIdentity(
            model: model, apiVersion: api,
            unit: serial.map { PumpUnit(serialNumber: $0, armSoftwareVersion: 0, mspSoftwareVersion: 0) })
    }

    @Test func aTslimWithThePairedSerialIsTrustedAtEveryVersion() {
        for api in [nil, ApiVersion(major: 2, minor: 5), ApiVersion(major: 3, minor: 2), ApiVersion(major: 4, minor: 1)]
        {
            #expect(PumpSession.isTrusted(Self.identity(.tslim, api: api), pairing: Self.pairing(.tslimX2)))
        }
    }

    @Test func aTslimIsNotTrustedWithoutThePairedSerial() {
        #expect(!PumpSession.isTrusted(Self.identity(.tslim, serial: 7), pairing: Self.pairing(.tslimX2)))
        #expect(!PumpSession.isTrusted(Self.identity(.tslim, serial: nil), pairing: Self.pairing(.tslimX2)))
        #expect(!PumpSession.isTrusted(Self.identity(.tslim), pairing: Self.pairing(.tslimX2, serial: nil)))
        #expect(!PumpSession.isTrusted(Self.identity(.tslim), pairing: nil))
    }

    /// The app's build takes a Mobi (the owner's decision of 2026-12-16), inside Tandem's window only.
    @Test func aMobiIsTrustedInsideTandemsWindow() {
        for api in [ApiVersion(major: 3, minor: 8), ApiVersion(major: 3, minor: 11)] {
            #expect(PumpSession.isTrusted(Self.identity(.mobi, api: api), pairing: Self.pairing(.mobi)), "\(api)")
        }
        for api in [ApiVersion(major: 3, minor: 5), ApiVersion(major: 4, minor: 0), nil] {
            #expect(
                !PumpSession.isTrusted(Self.identity(.mobi, api: api), pairing: Self.pairing(.mobi)),
                "\(String(describing: api))")
        }
    }

    /// The identity must be the model the pairing was made with, whichever way round.
    @Test func anIdentityThatIsntThePairedModelIsNotTrusted() {
        #expect(!PumpSession.isTrusted(Self.identity(.mobi), pairing: Self.pairing(.tslimX2)))
        #expect(!PumpSession.isTrusted(Self.identity(.tslim), pairing: Self.pairing(.mobi)))
        #expect(!PumpSession.isTrusted(Self.identity(nil), pairing: Self.pairing(.tslimX2)))
        #expect(!PumpSession.isTrusted(Self.identity(nil), pairing: Self.pairing(.unknown)))
    }

    /// A stored Mobi pairing is connected to in the app's build, the link told it's a Mobi.
    @Test func aStoredMobiPairingIsConnectedTo() async throws {
        let rig = Rig(paired: false, record: PumpSessionRecord(pairing: Self.pairing(.mobi)))
        try PairingSecrets(store: rig.secrets).store(.jpakeResume(derivedSecret: [1, 2, 3]))
        await rig.start()
        await rig.settle()
        #expect(rig.transport.commands.contains(.connect(ScriptedPump.peripheralID)))
        #expect(rig.connection.state.target?.model == .mobi)
    }

    /// The link is told the model the pairing was made with.
    @Test func theLinkTargetsThePairedModel() async {
        let rig = Rig(configure: { $0.unsupportedReads = [] })
        await rig.start()
        await rig.settle()
        #expect(rig.connection.state.target?.model == .tslim)
        #expect(await rig.session.state.link == .connected)
        await rig.stop()
    }

    /// A code of a kind the pump's model doesn't take is refused before anything is sent; a t:slim takes
    /// both kinds.
    @Test func aTslimTakesEitherKindOfCode() async {
        for code in ["123456", "ABCD-EFGH-IJKL-MNOP"] {
            let rig = Rig(paired: false)
            await rig.start()
            await #expect(throws: Never.self) {
                try await rig.session.pair(
                    peripheralID: ScriptedPump.peripheralID, advertisedName: "tslim X2 ***693", code: code)
            }
            #expect(rig.transport.commands.contains(.connect(ScriptedPump.peripheralID)), "\(code)")
            await rig.stop()
        }
    }
}
