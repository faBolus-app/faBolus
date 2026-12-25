import Foundation
import RemoteProtocol
import Testing
import faBolusCore

@testable import RemoteHost

/// A host answering the Mac: judged by the Mac's own bolus switch, never the watch's, and under its own name in
/// the ledger.
@MainActor
@Suite struct MacHostTests {
    private static func settings(mac: Bool, watch: Bool) -> RemoteSettings {
        RemoteSettings(
            access: .init(
                phoneReadOnly: false, remotesReadOnly: false, capabilities: .tslimX2, garminBolusEnabled: watch,
                macBolusEnabled: mac),
            remoteSizeLimitUnits: nil, preferences: WatchPreferences())
    }

    private func ready(_ settings: RemoteSettings, peer: RemotePeer) async -> HostRig {
        var state = PumpState()
        state.link = .connected
        let services = FakeServices()
        await services.set(state: state)
        let rig = HostRig(settings: settings, services: services, peer: peer)
        await rig.start()
        return rig
    }

    @Test(arguments: [(true, false), (false, true)])
    func itsConfigCarriesItsOwnSwitch(mac: Bool, watch: Bool) async throws {
        let settings = Self.settings(mac: mac, watch: watch)
        let onMac = await ready(settings, peer: .mac(0))
        let onWatch = await ready(settings, peer: .watch)
        #expect(try #require(onMac.link.state.config).bolusEnabled == mac)
        #expect(try #require(onWatch.link.state.config).bolusEnabled == watch)
        #expect((onMac.link.state.status?.bolusBlock == .watchBolusOff) == !mac)
        #expect((onWatch.link.state.status?.bolusBlock == .watchBolusOff) == !watch)
    }

    @Test func itsRequestsAreTheMacsInTheLedgerAndThePolicy() async throws {
        let rig = await ready(Self.settings(mac: true, watch: false), peer: .mac(0))
        await rig.receive(bolus("m1"))
        let request = try #require(await rig.services.composed.first)
        #expect(request.surface == .mac)
        #expect(request.ledgerKey == .init(peerId: "mac", requestId: "m1"))
    }

    /// The Mac's bolus outcome goes to the Mac alone.
    @Test func anotherRemotesOutcomeIsNotSentToIt() async {
        let rig = await ready(Self.settings(mac: true, watch: true), peer: .mac(0))
        func outcomes() -> Int { rig.transport.outcomes.count }
        await rig.host.pumpEvent(.bolusOutcome(.init(peerId: "garmin", requestId: "w1"), .delivering))
        await rig.settle()
        #expect(outcomes() == 0)
        await rig.host.pumpEvent(.bolusOutcome(.init(peerId: "mac", requestId: "m1"), .delivering))
        await rig.settle()
        #expect(outcomes() == 1)
    }

    /// The watch's files keep the names they had, and the Mac's are others.
    @Test func eachRemoteKeepsItsOwnFiles() {
        let folder = URL(fileURLWithPath: "/tmp/x")
        #expect(FileDismissResultStore.url(in: folder, for: .watch).lastPathComponent == "watch-dismiss-results.json")
        #expect(FileHandledCancelStore.url(in: folder, for: .watch).lastPathComponent == "watch-handled-cancels.json")
        #expect(FileDismissResultStore.url(in: folder, for: .mac(0)).lastPathComponent == "mac-dismiss-results.json")
        #expect(FileHandledCancelStore.url(in: folder, for: .mac(0)).lastPathComponent == "mac-handled-cancels.json")
        #expect(
            FileDismissResultStore.url(in: folder, for: .appleWatch).lastPathComponent
                == "apple-watch-dismiss-results.json")
        let files = RemotePeer.all.map { FileHandledCancelStore.url(in: folder, for: $0) }
        #expect(Set(files).count == RemotePeer.all.count && Set(RemotePeer.all.map(\.id)).count == files.count)
    }
}
