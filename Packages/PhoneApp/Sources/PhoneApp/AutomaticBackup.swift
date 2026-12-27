import CryptoKit
import Foundation
import Observation
import faBolusCore

/// The backups faBolus makes by itself: where they go, when one is worth making, and how the last went.
///
/// - One is made only when something changed since the last, while the app is open.
/// - Each day has a file of its own, and only a file this phone wrote that day, for this pump, is written over. So a new
///   phone's or a new pump's settings never replace the backup they are to be restored from.
/// - Nothing is ever deleted from the folder.
@Observable @MainActor
public final class AutomaticBackup {
    nonisolated public static let keychainService = "com.fabolus.app.backup"

    public enum Place: Hashable, Sendable {
        /// The app's own folder in iCloud Drive.
        case iCloud
        case folder(String)
    }

    /// What survives a relaunch: with the app's settings, and nothing of the pump's.
    private struct Saved: Codable {
        var isOn = false
        var usesICloud = false
        var bookmark: Data?
        var folderName: String?
        var isEncrypted = false
        var lastAt: Date?
        var lastName: String?
        /// Of what the last held, to tell whether anything changed.
        var lastDigest: Data?
        var lastPump: String?
    }

    static let key = "backup.automatic"
    private static let secret = "key"
    static let retryAfter: TimeInterval = 30 * 60

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let findICloud: @Sendable () async -> URL?
    @ObservationIgnored private let clock: @Sendable () -> Date
    private var saved: Saved { didSet { defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key) } }
    @ObservationIgnored private var writing = false
    /// Changes with where the backups go and how, and when they are turned off: a save under way then was for the ones
    /// before.
    @ObservationIgnored private var setup = 0
    @ObservationIgnored private var nextTry = Date.distantPast

    /// Why the last one couldn't be saved, until one is.
    public private(set) var problem: String?
    /// The app's own iCloud folder can be used; nil until it has been looked for.
    public private(set) var hasICloud: Bool?

    init(
        defaults: UserDefaults, secrets: any SecretStore, iCloudFolder: @escaping @Sendable () async -> URL?,
        clock: @escaping @Sendable () -> Date
    ) {
        self.defaults = defaults
        self.secrets = secrets
        findICloud = iCloudFolder
        self.clock = clock
        saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    public var isOn: Bool { saved.isOn }
    public var isEncrypted: Bool { saved.isEncrypted }
    public var lastSavedAt: Date? { saved.lastAt }
    public var place: Place? {
        if saved.usesICloud { return .iCloud }
        return saved.bookmark == nil ? nil : .folder(saved.folderName ?? "the folder you chose")
    }

    /// Looks for the app's own iCloud folder.
    public func lookForICloud() async { hasICloud = await findICloud() != nil }

    /// Turns it on, with a key from the user's passphrase or, with none, unencrypted. False when the key can't be kept.
    public func turnOn(key: BackupKey?, folder: URL?) -> Bool {
        var next = saved
        if let folder {
            guard let bookmark = try? BackupFolder.bookmark(folder) else {
                problem = "faBolus can’t save in that folder. Choose another one."
                return false
            }
            next.bookmark = bookmark
            next.folderName = folder.lastPathComponent
        }
        do { try secrets.setSecret(key?.saved, for: Self.secret) } catch {
            appLog.error("backup key not kept: \(error)")
            problem = "The passphrase couldn’t be saved on this iPhone, so automatic backup is off."
            return false
        }
        next.usesICloud = folder == nil
        next.isEncrypted = key != nil
        next.isOn = true
        // Another place, or another key: the next is made whatever the last held, and over no file already there.
        next.lastDigest = nil
        next.lastName = nil
        next.lastAt = nil
        saved = next
        setup += 1
        problem = nil
        nextTry = .distantPast
        return true
    }

    /// Turns it off. The files stay where they are, and the key goes.
    public func turnOff() {
        saved = Saved()
        setup += 1
        problem = nil
        try? secrets.setSecret(nil, for: Self.secret)
    }

    private func folder() async -> BackupFolder? {
        if saved.usesICloud { return await findICloud().map { BackupFolder(url: $0, picked: false) } }
        guard let bookmark = saved.bookmark, let (folder, isStale) = BackupFolder.resolve(bookmark) else { return nil }
        if isStale, let fresh = try? BackupFolder.bookmark(folder.url) { saved.bookmark = fresh }
        return folder
    }

    /// Worth asking for contents at all now.
    var mayTry: Bool { isOn && !writing && clock() >= nextTry }

    private static func digest(_ contents: BackupContents) -> Data? {
        var undated = contents
        undated.madeAt = Date(timeIntervalSince1970: 0)
        undated.appVersion = ""
        undated.pump = undated.pump?.undatedForDigest
        return (try? BackupFile.encoder.encode(undated)).map { Data(SHA256.hash(data: $0)) }
    }

    func isNews(_ contents: BackupContents) -> Bool { Self.digest(contents) != saved.lastDigest }

    /// Saves `contents`, from `pump` (a name for it that stays on this phone). True once it is in the folder.
    @discardableResult
    func save(_ contents: BackupContents, pump: String?) async -> Bool {
        guard isOn, !writing else { return false }
        writing = true
        defer { writing = false }
        let setup = setup
        var key: BackupKey?
        if saved.isEncrypted {
            // Never unencrypted instead: the user chose a passphrase.
            guard let kept = secrets.secret(for: Self.secret).flatMap(BackupKey.init(saved:)) else {
                return failed("The passphrase isn’t on this iPhone any more. Turn automatic backup off and on again.")
            }
            key = kept
        }
        let found = await folder()
        guard setup == self.setup else { return false }
        guard let folder = found else {
            return failed(
                saved.usesICloud
                    ? "iCloud Drive isn’t available. Check that you’re signed in to iCloud and iCloud Drive is on."
                    : "The folder can’t be found any more. Choose it again.")
        }
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(contents.madeAt)
        let (last, samePump) = (saved.lastName, saved.lastPump == pump)
        let sealing = key
        do {
            let name = try await Task.detached(priority: .utility) {
                let data = try BackupFile.data(contents, key: sealing)
                let name = Self.name(day: day, taken: try folder.names(), last: samePump ? last : nil)
                try folder.write(data, named: name)
                return name
            }.value
            // It went where they went before. The next goes where they go now.
            guard setup == self.setup else { return false }
            saved.lastAt = contents.madeAt
            saved.lastName = name
            saved.lastPump = pump
            saved.lastDigest = Self.digest(contents)
            problem = nil
            return true
        } catch {
            appLog.error("backup not saved: \(error)")
            guard setup == self.setup else { return false }
            if let problem = error as? BackupFile.Problem { return failed(problem.message) }
            return failed("The last backup couldn’t be saved. faBolus tries again while it’s open.")
        }
    }

    private func failed(_ why: String) -> Bool {
        problem = why
        nextTry = clock().addingTimeInterval(Self.retryAfter)
        return false
    }

    /// The day's file, or, where another phone or another pump has it, one beside it.
    nonisolated static func name(day: String, taken: [String], last: String?) -> String {
        func file(_ n: Int) -> String { "faBolus-backup-\(day)\(n == 1 ? "" : "-\(n)").\(BackupFile.fileExtension)" }
        if let last, last.hasPrefix("faBolus-backup-\(day)") { return last }
        var n = 1
        while taken.contains(file(n)) { n += 1 }
        return file(n)
    }

    // MARK: The backups there

    /// The backups in the app's own iCloud folder, and in the folder chosen: what a new phone can restore from.
    public func found() async -> [String] {
        guard let folder = await anyFolder() else { return [] }
        return await Task.detached { (try? folder.names()) ?? [] }.value
    }

    public func read(_ name: String) async throws -> Data {
        guard let folder = await anyFolder() else { throw BackupFolder.Failure.gone }
        return try await Task.detached { try folder.read(name) }.value
    }

    private func anyFolder() async -> BackupFolder? {
        if place != nil { return await folder() }
        return await findICloud().map { BackupFolder(url: $0, picked: false) }
    }
}
