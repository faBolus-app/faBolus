import Foundation
import TandemMessages
import faBolusCore

extension PumpSession {
    /// Reads the pump's version for its information screen: serial, part number, model number and software.
    /// PumpVersion goes out in every handshake, and a real Mobi is on record answering it, so a release build sends
    /// it. Each processor's software is read once a connection (`ReadGroup.software`), not here. A reply too short
    /// for its layout counts as none, never as zeros.
    public func readPumpVersion() async -> PumpVersionInfo? {
        guard state.link.isConnected,
            case .reply(let reply) = await exchange(PumpVersionRequest(), priority: .user),
            let version = reply.message as? PumpVersionResponse, version.cargo.count >= PumpVersionResponse.props.size
        else { return nil }
        return PumpVersionInfo(
            serialNumber: version.serialNum, partNumber: version.partNum, armSoftwareVersion: version.armSwVer,
            mspSoftwareVersion: version.mspSwVer, modelNumber: version.modelNum)
    }
}
