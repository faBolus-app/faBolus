import Foundation

/// What was sent to the Apple Watch over the last day and when, for the diagnostics file: how fresh the watch could be, and
/// what it was not sent. Times only, never a glucose value.
struct WatchSendLog {
    enum Entry: Sendable, Equatable {
        /// The watch app came to the front, or left it.
        case opened, closed
        /// Left for the watch app to find; `reading` is when the glucose in it was measured, epoch seconds.
        case left(reading: Int?)
        case face(reading: Int?, updatesLeft: Int)
    }

    private var entries: [(entry: Entry, at: Date)] = []
    private var live = (sent: 0, unanswered: 0)
    static let span: TimeInterval = 24 * 3600
    /// The latest of each kind, so that a busy one doesn't push out the others.
    static let shown = 60

    mutating func add(_ entry: Entry, at date: Date) {
        entries.append((entry, date))
        entries.removeAll { date.timeIntervalSince($0.at) > Self.span }
        // A clock set back leaves entries ahead of it, which age no further.
        if entries.count > 2000 { entries.removeFirst(entries.count - 2000) }
    }

    /// Live messages go every few seconds while the app is open, so they are only counted.
    mutating func sentLive(answered: Bool) {
        live.sent += 1
        if !answered { live.unanswered += 1 }
    }

    func lines(now: Date) -> [String] {
        let iso = ISO8601DateFormatter()
        func age(_ reading: Int?, _ at: Date) -> String {
            reading.map { "reading \(max(0, Int(at.timeIntervalSince1970) - $0)) s old" } ?? "no reading"
        }
        func list(_ title: String, _ line: ((Entry, Date)) -> String?) -> [String] {
            let all = entries.compactMap { entry in
                line((entry.entry, entry.at)).map { "  \(iso.string(from: entry.at)) \($0)" }
            }
            return ["\(title) in the last day: \(all.count)"] + all.suffix(Self.shown)
        }
        return ["Live messages since faBolus started: \(live.sent), not answered: \(live.unanswered)"]
            + list("Watch app opened or closed") {
                switch $0.0 {
                case .opened: return "opened"
                case .closed: return "closed"
                default: return nil
                }
            }
            + list("Watch face updates") {
                guard case .face(let reading, let left) = $0.0 else { return nil }
                return "\(age(reading, $0.1)), \(left) left"
            }
            + list("Left for a closed watch app") {
                guard case .left(let reading) = $0.0 else { return nil }
                return age(reading, $0.1)
            }
    }
}
