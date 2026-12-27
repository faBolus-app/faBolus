import CryptoKit
import Foundation
import faBolusCore

/// Names each uploaded record. The same pump record always gets the same name, so sending it again replaces it on
/// the site rather than adding insulin that was never given.
///
/// The name is a UUID from an HMAC of the pump record, under a key made once on this phone: the pump's serial can't
/// be worked out from what the site shows. Another phone has another key, and so other names.
public struct RecordIdentity: Sendable {
    public static let keyLength = 32
    private let key: SymmetricKey

    /// `nil` when `key` isn't `keyLength` bytes: a damaged key must not quietly name everything anew.
    public init?(key: Data) {
        guard key.count == Self.keyLength else { return nil }
        self.key = SymmetricKey(data: key)
    }

    public static func newKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    func name(_ record: PumpRecordID, _ kind: UploadItem.Kind) -> String {
        name("\(kind.rawValue)|\(record.pump)|\(record.sequence)|\(record.pumpTime)")
    }

    /// Of a sensor, by when it started: the pump gives it no number. The time is read again and again, a little off.
    func name(sensorStarted: Date) -> String {
        let started = sensorStarted.timeIntervalSince1970 / SentLedger.sameSensor
        return name("\(UploadItem.Kind.sensorChange.rawValue)|\(Int(started.rounded()))")
    }

    private func name(_ text: String) -> String {
        var bytes = Array(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key).prefix(16))
        // A UUID of version 8, the one for an application's own scheme.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        return UUID(uuid: uuid).uuidString.lowercased()
    }
}
