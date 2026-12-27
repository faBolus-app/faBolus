import Foundation

/// A folder backups are kept in: the app's own in iCloud Drive, or one the user picked. Every read and write goes through
/// a file coordinator, as iCloud and other apps use the same files.
struct BackupFolder: Sendable {
    enum Failure: Error { case gone }
    /// How long a file is waited for while another app, or iCloud, has it.
    static let patience: TimeInterval = 60

    let url: URL
    /// The user picked it, so iOS lets the app in only between a start and a stop.
    let picked: Bool

    /// One a bookmark was kept of, and whether the bookmark should be made again; nil once iOS can't find it.
    static func resolve(_ bookmark: Data) -> (folder: BackupFolder, isStale: Bool)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) else { return nil }
        return (BackupFolder(url: url, picked: true), stale)
    }

    static func bookmark(_ url: URL) throws -> Data {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData()
    }

    private func inside<T>(_ work: () throws -> T) rethrows -> T {
        let opened = picked && url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        return try work()
    }

    func write(_ data: Data, named name: String) throws {
        try inside {
            // Its own is made when needed. One the user picked and has since deleted isn't: they would never look there.
            if picked {
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue
                else {
                    throw Failure.gone
                }
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            var refused: NSError?
            var failed: (any Error)?
            let coordinator = NSFileCoordinator()
            // A wait with no end would keep every later backup from being made. Cancelling it once it's done does nothing.
            let giveUp = DispatchWorkItem { coordinator.cancel() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.patience, execute: giveUp)
            defer { giveUp.cancel() }
            coordinator.coordinate(
                writingItemAt: url.appendingPathComponent(name), options: .forReplacing, error: &refused
            ) { target in
                do { try data.write(to: target, options: .atomic) } catch { failed = error }
            }
            if let error = failed ?? refused { throw error }
        }
    }

    /// The backups in it, the newest name first. One still in iCloud is there by name alone (`.name.icloud`).
    func names() throws -> [String] {
        try inside {
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            let found = try FileManager.default.contentsOfDirectory(atPath: url.path).map { name in
                name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(7)) : name
            }
            return Set(found.filter { $0.hasSuffix("." + BackupFile.fileExtension) }).sorted(by: Self.isNewer)
        }
    }

    /// By the day in its name, then the day's second file after its first.
    static func isNewer(_ a: String, _ b: String) -> Bool {
        func bare(_ name: String) -> String { String(name.dropLast(BackupFile.fileExtension.count + 1)) }
        return bare(a).compare(bare(b), options: .numeric) == .orderedDescending
    }

    /// Reads one, waiting while iCloud brings it.
    func read(_ name: String) throws -> Data {
        try inside { try Self.read(url.appendingPathComponent(name)) }
    }

    /// Reads a file the user picked.
    static func readPicked(_ url: URL) throws -> Data {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        return try read(url)
    }

    private static func read(_ url: URL) throws -> Data {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var refused: NSError?
        var result: Result<Data, any Error> = .failure(Failure.gone)
        NSFileCoordinator().coordinate(readingItemAt: url, error: &refused) { source in
            result = Result {
                // Before it is in memory: a file picked by mistake may be a film.
                let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= BackupFile.largest else { throw BackupFile.Problem.notABackup }
                return try Data(contentsOf: source)
            }
        }
        if let refused { throw refused }
        return try result.get()
    }
}
