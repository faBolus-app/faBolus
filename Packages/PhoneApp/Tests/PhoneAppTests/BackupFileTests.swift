import Alerts
import Foundation
import HueLights
import PumpScript
import Testing
import faBolusCore

@testable import PhoneApp

/// The backup file: opened whole or not at all.
@MainActor
@Suite struct BackupFileTests {
    static let passphrase = "correct horse battery"

    static func contents(_ settings: [String: JSONValue]? = nil) -> BackupContents {
        var pump = PumpSettingsBackup(model: .mobi)
        pump.maxBolusMilliunits = .init(12_500, at: Date(timeIntervalSince1970: 1_800_000_000))
        return BackupContents(
            madeAt: Date(timeIntervalSince1970: 1_800_000_000.75), appVersion: "0.4.0",
            app: AppSettingsBackup(
                settings: settings ?? AppSettings(defaults: MemoryDefaults()).backupValues(), alerts: AlertPolicy(),
                hue: HueSettings(), backupCGM: "dexcom-g7", nightscout: ["basal"], macsMayBolus: [],
                connections: [.pump]), pump: pump)
    }

    /// Few rounds: these tests are of the file, not of how slow a guess is.
    static func key(_ passphrase: String = BackupFileTests.passphrase) throws -> BackupKey {
        try #require(BackupKey(passphrase: passphrase, rounds: 100_000))
    }

    private func problem(_ data: Data, passphrase: String? = nil) -> BackupFile.Problem? {
        do {
            _ = try BackupFile.open(data, passphrase: passphrase)
            return nil
        } catch { return error as? BackupFile.Problem }
    }

    /// The file with its JSON changed.
    private func changed(_ data: Data, _ change: (inout [String: Any]) -> Void) throws -> Data {
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        change(&json)
        return try JSONSerialization.data(withJSONObject: json, options: .sortedKeys)
    }

    /// An unencrypted file whose contents were changed and sealed again, as another app might write it.
    private func rewritten(_ change: (inout [String: Any]) -> Void) throws -> Data {
        let json = try JSONSerialization.jsonObject(with: BackupFile.encoder.encode(Self.contents()))
        var contents = try #require(json as? [String: Any])
        change(&contents)
        let payload = try JSONSerialization.data(withJSONObject: contents)
        return try BackupFile.encoder.encode(
            BackupFile.Envelope(
                format: BackupFile.format, version: 1, encryption: nil, sha256: Data(sha256(payload)), payload: payload)
        )
    }

    @Test func itOpensAsItWasSaved() throws {
        let contents = Self.contents()
        #expect(try BackupFile.open(BackupFile.data(contents, key: nil), passphrase: nil) == contents)
        let sealed = try BackupFile.data(contents, key: Self.key())
        #expect(try BackupFile.isEncrypted(sealed))
        #expect(try BackupFile.open(sealed, passphrase: Self.passphrase) == contents)
    }

    @Test func anEncryptedFileSaysNothingWithoutItsPassphrase() throws {
        let sealed = try BackupFile.data(Self.contents(), key: Self.key())
        #expect(problem(sealed) == .needsPassphrase)
        #expect(problem(sealed, passphrase: "correct horse batterz") == .wrongPassphrase)
        let text = String(decoding: sealed, as: UTF8.self)
        #expect(!text.contains("maxBolus") && !text.contains("mobi") && !text.contains("0.4.0"))
        // Two of the same differ: neither says that nothing changed.
        #expect(try BackupFile.data(Self.contents(), key: Self.key()) != sealed)
    }

    /// The same passphrase typed on a keyboard that composes its letters.
    @Test func aPassphraseIsItsLettersNotTheirCodes() throws {
        let sealed = try BackupFile.data(Self.contents(), key: Self.key("caf\u{e9} au lait"))
        #expect(problem(sealed, passphrase: "cafe\u{301} au lait") == nil)
        #expect(BackupKey(passphrase: "short") == nil)
    }

    @Test func aFileFromANewerFaBolusIsRefused() throws {
        let data = try BackupFile.data(Self.contents(), key: nil)
        #expect(problem(try changed(data) { $0["version"] = 2 }) == .newer)
        // Whatever shape a newer one has.
        #expect(problem(Data(#"{"format":"faBolus backup","version":7,"parts":[1]}"#.utf8)) == .newer)
    }

    /// A file that wouldn't open again is never made, and says why.
    @Test func aBackupThatWouldNotOpenIsNotMade() throws {
        var contents = Self.contents()
        let profile = PumpSettingsBackup.Profile(
            name: "Weekday", insulinDurationMinutes: 300, carbEntryEnabled: true,
            segments: [.init(startMinute: 0, basalMilliunits: 800, carbRatioMilli: 10_000)])
        func pump(_ list: [PumpSettingsBackup.Profile]) -> PumpSettingsBackup {
            var pump = PumpSettingsBackup(model: .mobi)
            pump.profiles = .init(.init(active: "Weekday", list: list, onlyActive: false), at: contents.madeAt)
            return pump
        }
        contents.pump = pump([profile])
        #expect(try BackupFile.open(BackupFile.data(contents, key: nil), passphrase: nil) == contents)
        contents.pump = pump([profile, profile])
        #expect(throws: BackupFile.Problem.sameNames) { try BackupFile.data(contents, key: nil) }
        contents.pump = pump([])
        #expect(throws: BackupFile.Problem.wouldNotOpen) { try BackupFile.data(contents, key: nil) }
    }

    @Test func aDamagedFileIsRefused() throws {
        for data in [
            try BackupFile.data(Self.contents(), key: nil), try BackupFile.data(Self.contents(), key: Self.key())
        ] {
            #expect(problem(data.prefix(data.count / 2), passphrase: Self.passphrase) == .damaged)
            let flipped = try changed(data) {
                let payload = Data(base64Encoded: $0["payload"] as? String ?? "") ?? Data()
                var bytes = [UInt8](payload)
                bytes[bytes.count / 2] ^= 1
                $0["payload"] = Data(bytes).base64EncodedString()
            }
            #expect(problem(flipped, passphrase: Self.passphrase) == .damaged)
            #expect(problem(try changed(data) { $0["sha256"] = nil }, passphrase: Self.passphrase) == .damaged)
        }
    }

    /// The header is sealed with the contents: fewer rounds can't be written into someone's file.
    @Test func aChangedHeaderDoesNotOpen() throws {
        let sealed = try BackupFile.data(Self.contents(), key: Self.key())
        for (rounds, expected) in [
            (100_001, BackupFile.Problem.wrongPassphrase), (1, .unreadable), (900_000_000, .unreadable)
        ] {
            let data = try changed(sealed) {
                var encryption = $0["encryption"] as? [String: Any] ?? [:]
                encryption["rounds"] = rounds
                $0["encryption"] = encryption
            }
            #expect(problem(data, passphrase: Self.passphrase) == expected)
        }
    }

    @Test func somethingElseIsNotABackup() {
        for text in ["", "hello", "{}", "[1]", #"{"format":"other","version":1}"#] {
            #expect(problem(Data(text.utf8)) == .notABackup, "\(text)")
        }
    }

    /// Nothing is guessed: a part this app can't read refuses the file rather than coming back as a default.
    @Test func aPartlyReadableFileIsRefused() throws {
        #expect(problem(try rewritten { _ in }) == nil)
        let changes: [(String, (inout [String: Any]) -> Void)] = [
            ("a part it doesn't know", { $0["future"] = 1 }),
            ("a missing part", { $0["app"] = nil }),
            ("a pump setting it doesn't know", { Self.edit(&$0, "pump") { $0["newSetting"] = true } }),
            ("a value of the wrong type", { Self.edit(&$0, "pump") { $0["model"] = "omnipod" } }),
            ("an alert switch it doesn't know", { Self.edit(&$0, "app", "alerts") { $0["off"] = ["newAlert"] } }),
            ("a repeat it doesn't know", { Self.edit(&$0, "app", "alerts") { $0["repeatInterval"] = "hourly" } }),
            ("lights it can't read", { Self.edit(&$0, "app", "hue") { $0["dayMode"] = "disco" } })
        ]
        for (what, change) in changes { #expect(problem(try rewritten(change)) == .unreadable, "\(what)") }
    }

    private static func edit(_ json: inout [String: Any], _ path: String..., change: (inout [String: Any]) -> Void) {
        func edit(_ json: inout [String: Any], _ path: ArraySlice<String>) {
            guard let key = path.first else { return change(&json) }
            var inner = json[key] as? [String: Any] ?? [:]
            edit(&inner, path.dropFirst())
            json[key] = inner
        }
        edit(&json, path[...])
    }

    /// A setting with a value the app wouldn't keep, or no such setting: refused before anything is changed.
    @Test func aSettingTheAppWouldNotKeepIsRefused() async throws {
        let good = AppSettings(defaults: MemoryDefaults()).backupValues()
        #expect(AppSettings.accepts(good))
        let bad: [(String, JSONValue)] = [
            ("bolusIncrement", .number(0.37)), ("bolusIncrement", .string("0.05")), ("glucoseStaleMinutes", .number(7)),
            ("detailsOrder", .array([.string("nothing")])), ("glucosePlotFloor", .number(9000)),
            ("garminDefaultScreen", .string("bolus")), ("remoteBolusCeiling", .number(-1)),
            ("noSuchSetting", .bool(true)),
            // This phone's own, which no backup holds.
            ("hasCompletedOnboarding", .bool(true)), ("macsMayBolus", .array([.number(0)]))
        ]
        for (key, value) in bad {
            var values = good
            values[key] = value
            #expect(!AppSettings.accepts(values), "\(key) \(value)")
            let data = try BackupFile.data(Self.contents(values), key: nil)
            guard case .failure(.unreadable) = await AppModel.openBackup(data, passphrase: nil) else {
                Issue.record("\(key) opened")
                continue
            }
        }
    }

    /// One from before a setting existed restores the rest.
    @Test func anOlderFileWithoutASettingOpens() throws {
        var values = AppSettings(defaults: MemoryDefaults()).backupValues()
        values["tiaMode"] = nil
        #expect(AppSettings.accepts(values))
        let old = try rewritten { Self.edit(&$0, "app", "alerts") { $0["quietSwitches"] = nil } }
        #expect(problem(old) == nil)
    }
}
