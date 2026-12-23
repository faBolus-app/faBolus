import Foundation

/// Where the host keeps the request IDs of the watch's last few cancels, so a copy of one the link delivers
/// after a relaunch isn't acted on again. Acted on again, it would start a cancel with no bolus named, and with
/// two boluses running (a bolus all now beside an extended bolus's later part) stop the one the first copy left.
public protocol HandledCancelPersisting: Sendable {
    func load() -> [String]
    func save(_ requestIds: [String]) throws
}

/// The IDs in a JSON file beside the ledger.
public struct FileHandledCancelStore: HandledCancelPersisting {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static func url(in directory: URL, for peer: RemotePeer = .watch) -> URL {
        directory.appendingPathComponent("\(peer.filePrefix)-handled-cancels.json")
    }

    /// A missing or unreadable file is none: the worst a lost one costs is a late copy acted on, as before.
    public func load() -> [String] {
        guard let data = try? Data(contentsOf: url), let ids = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return ids
    }

    public func save(_ requestIds: [String]) throws {
        try JSONEncoder().encode(requestIds).write(
            to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
