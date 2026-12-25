import Foundation
import WatchLink
import os

/// One run of the app, from its launch to its end, as the diagnostics export shows it later: how its watch link did,
/// and both links' sections as they last stood. It holds no glucose, dose, alert or pairing code.
struct DiagnosticsRun: Codable, Equatable {
    /// A time the watch link's sends were stuck (`WatchLinkState.sendsStuck`); `to` is `nil` while they still are.
    struct Stuck: Codable, Equatable {
        var from: Date
        var to: Date?
    }

    var startedAt: Date
    /// When this was last written, so the run ended at some time after it.
    var savedAt: Date
    /// The version and the commit it was built from: both builds of one version are told apart.
    var build: String
    var transmits = 0
    var delivered = 0
    var transientFailures = 0
    var stalls = 0
    var lateCompletions = 0
    var dropsDuringSend = 0
    var reregistrations = 0
    var received = 0
    var stuck: [Stuck] = []
    /// The two links' sections of the export; dropped from all but the newest runs.
    var details: [String]?

    mutating func take(_ watch: WatchLinkState, now: Date) {
        let t = watch.telemetry
        transmits = t.transmits
        delivered = t.delivered
        transientFailures = t.transientFailures
        stalls = t.stalls
        lateCompletions = t.lateCompletions
        dropsDuringSend = t.dropsDuringSend
        reregistrations = t.reregistrations
        received = t.received
        let open = stuck.last.map { $0.to == nil } ?? false
        if watch.sendsStuck, !open {
            stuck.append(.init(from: now))
            if stuck.count > DiagnosticsHistory.maxStuckKept { stuck.removeFirst() }
        } else if !watch.sendsStuck, open {
            stuck[stuck.count - 1].to = now
        }
    }

    func summary(_ iso: ISO8601DateFormatter) -> String {
        var parts = [
            "\(iso.string(from: startedAt)) to \(iso.string(from: savedAt)), \(build)",
            "sent \(transmits), delivered \(delivered), failed \(transientFailures), stalls \(stalls) "
                + "(answered late \(lateCompletions)), drops during a send \(dropsDuringSend), "
                + "re-registrations \(reregistrations), received \(received)"
        ]
        if stuck.isEmpty {
            parts.append("never stuck")
        } else {
            let times = stuck.map {
                "\(iso.string(from: $0.from)) to \($0.to.map(iso.string(from:)) ?? "the end of the run")"
            }
            parts.append("STUCK " + times.joined(separator: ", "))
        }
        return parts.joined(separator: " | ")
    }
}

/// The app's last runs, in a file beside the ledger, so what led to a problem is still there after the restart that
/// cleared it, and one build can be compared with another. The current run is written every few minutes and at each
/// turn worth keeping; a run iOS ends without a word loses only what came after the last write.
@MainActor
final class DiagnosticsHistory {
    nonisolated static let maxRuns = 100
    /// Earlier runs kept with their details, beside the current one.
    nonisolated static let maxDetailed = 5
    nonisolated static let maxStuckKept = 20
    static let saveEvery: TimeInterval = 5 * 60
    private static let log = Logger(subsystem: "com.fabolus.app", category: "diagnostics")

    private let url: URL?
    private(set) var current: DiagnosticsRun
    /// `nil` until the file has been read.
    private var earlier: [DiagnosticsRun]?

    /// - Parameter directory: `nil` keeps nothing past the run.
    init(directory: URL?, build: String, now: Date) {
        url = directory?.appendingPathComponent("diagnostics-runs.json")
        current = DiagnosticsRun(startedAt: now, savedAt: now, build: build)
    }

    func take(_ watch: WatchLinkState, now: Date) { current.take(watch, now: now) }

    func isDue(now: Date) -> Bool { abs(now.timeIntervalSince(current.savedAt)) >= Self.saveEvery }

    /// - Parameter details: the links' sections now; `nil` keeps the last ones.
    func save(details: [String]? = nil, now: Date) {
        current.savedAt = now
        if let details { current.details = details }
        guard let url else { return }
        do {
            var runs = try load(url) + [current]
            runs = Array(runs.suffix(Self.maxRuns))
            for i in runs.indices.dropLast(Self.maxDetailed + 1) { runs[i].details = nil }
            try JSONEncoder().encode(runs).write(
                to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Self.log.error("diagnostics not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// The runs before this one, oldest first.
    var earlierRuns: [DiagnosticsRun] { url.flatMap { try? load($0) } ?? [] }

    /// Forgets the runs before this one.
    func erase() {
        earlier = []
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    /// Read once. A file that's there and can't be opened throws, so a save never replaces what it couldn't read; one
    /// that opens and doesn't decode has nothing to lose.
    private func load(_ url: URL) throws -> [DiagnosticsRun] {
        if let earlier { return earlier }
        var runs: [DiagnosticsRun] = []
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            runs = (try? JSONDecoder().decode([DiagnosticsRun].self, from: data)) ?? []
        }
        earlier = runs
        return runs
    }

    /// The export's section, newest first; empty when there is no earlier run.
    var text: [String] {
        let iso = ISO8601DateFormatter()
        let runs = earlierRuns
        guard !runs.isEmpty else { return ["None kept"] }
        var out = ["Each run of the app, newest first. A run's end is when it was last written, up to 5 minutes early."]
        out += runs.reversed().map { "  " + $0.summary(iso) }
        for run in runs.reversed() {
            guard let details = run.details else { continue }
            out.append("\n### Run from \(iso.string(from: run.startedAt)), as of \(iso.string(from: run.savedAt))")
            out += details
        }
        return out
    }
}
