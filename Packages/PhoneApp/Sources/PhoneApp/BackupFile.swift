import CommonCrypto
import CryptoKit
import Foundation
import faBolusCore

/// What a backup holds: the app's settings and what the pump last said of its own. No pairing, password, token, bolus
/// record or history is in it (`AppSettingsBackup`, `PumpSettingsBackup`).
public struct BackupContents: Codable, Hashable, Sendable {
    public var madeAt: Date
    public var appVersion: String
    public var app: AppSettingsBackup
    /// Nil when no pump had been read.
    public var pump: PumpSettingsBackup?

    public init(madeAt: Date, appVersion: String, app: AppSettingsBackup, pump: PumpSettingsBackup?) {
        self.madeAt = Date(timeIntervalSince1970: madeAt.timeIntervalSince1970.rounded(.down))
        self.appVersion = appVersion
        self.app = app
        self.pump = pump
    }

    /// The same settings, whenever each backup was made.
    public func sameSettings(as other: BackupContents) -> Bool {
        guard app == other.app else { return false }
        switch (pump, other.pump) {
        case (nil, nil): return true
        case (let mine?, let theirs?): return mine.sameSettings(as: theirs)
        default: return false
        }
    }
}

/// The key a passphrase makes, with what it takes to make it again. Kept in the Keychain for the automatic backups, so the
/// passphrase itself is kept nowhere.
public struct BackupKey: Sendable, Hashable {
    /// OWASP's figure for PBKDF2 with SHA-256.
    static let standardRounds = 600_000
    /// What a file may ask for: fewer is no protection, more would hang the app.
    static let allowedRounds = 100_000...10_000_000
    static let saltLength = 16
    static let keyLength = 32
    public static let shortestPassphrase = 8

    let salt: Data
    let rounds: Int
    let key: Data

    /// A new key for `passphrase`. Takes a good part of a second, on purpose: call it off the main actor.
    public init?(passphrase: String) {
        self.init(passphrase: passphrase, rounds: Self.standardRounds)
    }

    init?(passphrase: String, rounds: Int) {
        guard passphrase.count >= Self.shortestPassphrase else { return nil }
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        self.init(passphrase: passphrase, salt: salt, rounds: rounds)
    }

    init?(passphrase: String, salt: Data, rounds: Int) {
        guard Self.allowedRounds.contains(rounds), salt.count == Self.saltLength else { return nil }
        // The same letters typed on another keyboard may be other code points.
        let typed = Data(passphrase.precomposedStringWithCompatibilityMapping.utf8)
        var key = Data(count: Self.keyLength)
        let status = key.withUnsafeMutableBytes { key in
            salt.withUnsafeBytes { salt in
                typed.withUnsafeBytes { typed in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), typed.bindMemory(to: CChar.self).baseAddress, typed.count,
                        salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                        key.bindMemory(to: UInt8.self).baseAddress, Self.keyLength)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        self.salt = salt
        self.rounds = rounds
        self.key = key
    }

    /// As the Keychain keeps it.
    var saved: String { "\(rounds) \(salt.base64EncodedString()) \(key.base64EncodedString())" }

    init?(saved: String) {
        let parts = saved.split(separator: " ")
        guard parts.count == 3, let rounds = Int(parts[0]), Self.allowedRounds.contains(rounds),
            let salt = Data(base64Encoded: String(parts[1])), salt.count == Self.saltLength,
            let key = Data(base64Encoded: String(parts[2])), key.count == Self.keyLength
        else { return nil }
        self.salt = salt
        self.rounds = rounds
        self.key = key
    }
}

/// A backup as a file: JSON around the contents, which are encrypted when the user chose a passphrase. A file is opened
/// whole or not at all: one from a newer faBolus, a damaged one, or one with any part this app can't read changes nothing.
public enum BackupFile {
    static let format = "faBolus backup"
    /// Raised for a file an older faBolus would misread. A setting added needs no raise: an older one refuses it by name.
    static let version = 1
    public static let fileExtension = "fabolusbackup"
    /// Far more than any backup.
    static let largest = 4_000_000

    public enum Problem: Error, Hashable, Sendable {
        case notABackup, newer, damaged, unreadable
        case needsPassphrase, wrongPassphrase
        /// Not saved, as it wouldn't open again.
        case sameNames, wouldNotOpen

        public var message: String {
            switch self {
            case .notABackup: return "This isn’t a faBolus backup. Nothing was changed."
            case .newer: return "This backup was made by a newer version of faBolus. Update faBolus, then try again."
            case .damaged: return "This backup is damaged, so none of it was used. Try another one."
            case .unreadable:
                return "This backup has something this version of faBolus can’t read, so none of it was used. Update "
                    + "faBolus, then try again."
            case .needsPassphrase: return "This backup is encrypted. Enter its passphrase."
            case .wrongPassphrase: return "That passphrase doesn’t open this backup."
            case .sameNames:
                return "Two of the pump’s profiles have the same name, so a backup couldn’t be restored. Rename one of "
                    + "them, then back up again."
            case .wouldNotOpen: return "The backup couldn’t be read back after it was made, so it wasn’t saved."
            }
        }
    }

    struct Envelope: Codable {
        struct Encryption: Codable {
            var method = "AES-256-GCM"
            var derivation = "PBKDF2-HMAC-SHA256"
            var rounds: Int
            var salt: Data
        }
        var format: String
        var version: Int
        var encryption: Encryption?
        /// Of `payload`, so a damaged file is told from a wrong passphrase.
        var sha256: Data
        var payload: Data
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// `contents` as a file, encrypted with `key` when there is one. Throws for one that wouldn't open again: better known
    /// now than on the phone it is to be restored to.
    public static func data(_ contents: BackupContents, key: BackupKey?) throws -> Data {
        if contents.pump?.hasProfilesOfOneName == true { throw Problem.sameNames }
        var payload = try encoder.encode(contents)
        guard (try? opened(payload)) == contents else { throw Problem.wouldNotOpen }
        var encryption: Envelope.Encryption?
        if let key {
            let header = Envelope.Encryption(rounds: key.rounds, salt: key.salt)
            let sealed = try AES.GCM.seal(payload, using: SymmetricKey(data: key.key), authenticating: bound(header))
            guard let combined = sealed.combined else { throw Problem.unreadable }
            payload = combined
            encryption = header
        }
        return try encoder.encode(
            Envelope(
                format: format, version: version, encryption: encryption, sha256: Data(SHA256.hash(data: payload)),
                payload: payload))
    }

    /// What the contents are sealed with, so the header can't be changed without the file refusing to open.
    private static func bound(_ e: Envelope.Encryption) -> Data {
        Data("\(format)|\(version)|\(e.method)|\(e.derivation)|\(e.rounds)|\(e.salt.base64EncodedString())".utf8)
    }

    public static func isEncrypted(_ data: Data) throws -> Bool { try envelope(data).encryption != nil }

    /// Opens a file. With a passphrase it takes a good part of a second: call it off the main actor.
    public static func open(_ data: Data, passphrase: String?) throws -> BackupContents {
        let envelope = try envelope(data)
        var payload = envelope.payload
        if let encryption = envelope.encryption {
            guard let passphrase, !passphrase.isEmpty else { throw Problem.needsPassphrase }
            guard let key = BackupKey(passphrase: passphrase, salt: encryption.salt, rounds: encryption.rounds) else {
                throw Problem.unreadable
            }
            guard let box = try? AES.GCM.SealedBox(combined: payload) else { throw Problem.damaged }
            guard
                let opened = try? AES.GCM.open(
                    box, using: SymmetricKey(data: key.key), authenticating: bound(encryption))
            else { throw Problem.wrongPassphrase }
            payload = opened
        }
        return try opened(payload)
    }

    private static func opened(_ payload: Data) throws -> BackupContents {
        guard let json = try? decoder.decode(JSONValue.self, from: payload) else { throw Problem.damaged }
        guard let contents = try? json.whole(BackupContents.self), contents.pump?.isWellFormed != false else {
            throw Problem.unreadable
        }
        return contents
    }

    private static func envelope(_ data: Data) throws -> Envelope {
        guard data.count <= largest, case .object(let top)? = try? decoder.decode(JSONValue.self, from: data),
            top["format"] == .string(format), case .number(let made)? = top["version"]
        else {
            // A backup cut short is no JSON any more, but still says what it was.
            let start = String(decoding: data.prefix(2048), as: UTF8.self)
            throw start.contains("\"format\":\"\(format)\"") ? Problem.damaged : Problem.notABackup
        }
        // Before anything else is read of it: a newer file may have another shape.
        guard made <= Double(version) else { throw Problem.newer }
        guard let envelope = try? JSONValue.object(top).whole(Envelope.self), envelope.version == version else {
            throw Problem.damaged
        }
        if let e = envelope.encryption {
            let known = Envelope.Encryption(rounds: e.rounds, salt: e.salt)
            guard e.method == known.method, e.derivation == known.derivation,
                BackupKey.allowedRounds.contains(e.rounds)
            else { throw Problem.unreadable }
        }
        guard Data(SHA256.hash(data: envelope.payload)) == envelope.sha256 else { throw Problem.damaged }
        return envelope
    }
}
