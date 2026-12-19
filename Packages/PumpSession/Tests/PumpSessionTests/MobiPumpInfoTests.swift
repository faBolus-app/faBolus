import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The pump information screen's read: PumpVersion alone, in every build, giving the pump's own numbers.
@MainActor
@Suite struct MobiPumpInfoTests {
    @Test func itReadsThePumpsVersion() async {
        let rig = Rig(model: .mobi, configure: { $0.partNumber = 1_005_678 })
        await rig.startHeld()
        let session = rig.session
        let before = rig.pump.arrivals(of: PumpVersionRequest.self).count
        let info = await rig.run(upTo: 30) { await session.readPumpVersion() } ?? nil
        #expect(
            info
                == PumpVersionInfo(
                    serialNumber: 1693, partNumber: 1_005_678, armSoftwareVersion: rig.pump.softwareVersion,
                    mspSoftwareVersion: rig.pump.softwareVersion, modelNumber: 1_004_000))
        // One PumpVersion, and nothing else asked for the screen.
        #expect(rig.pump.arrivals(of: PumpVersionRequest.self).count == before + 1)
    }

    /// With no link, nothing is sent and nothing is shown as read.
    @Test func withNoLinkItReadsNothing() async {
        let rig = Rig(model: .mobi)
        #expect(await rig.session.readPumpVersion() == nil)
        #expect(rig.pump.arrivals(of: PumpVersionRequest.self).isEmpty)
    }
}
