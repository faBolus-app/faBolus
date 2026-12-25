import RemoteClient

/// A message over whichever screen shows, for what the screen itself can't say. A note tells what happened and goes by
/// itself; a warning asks the user to act, and stays until it is closed.
public struct Banner: Sendable, Equatable {
    public struct Message: Sendable, Equatable {
        public var text: String
        public var isWarning: Bool
        var at: Double
    }

    private var note: Message?
    private var warnings: [Message] = []

    static let noteSeconds = 3.0
    /// A warning can come up under a tap already on its way, so for this long a tap doesn't close it.
    static let settleSeconds = 0.6
    static let maxWarnings = 3

    public init() {}

    /// The newest warning, or the note while there's none.
    public var shown: Message? { warnings.last ?? note }

    mutating func note(_ text: String, _ now: ClientTime) {
        // By the time a warning is closed it would be old news.
        guard warnings.isEmpty else { return }
        note = Message(text: text, isWarning: false, at: now.uptime)
    }

    mutating func warn(_ text: String, _ now: ClientTime) {
        note = nil
        warnings.removeAll { $0.text == text }
        warnings.append(Message(text: text, isWarning: true, at: now.uptime))
        if warnings.count > Self.maxWarnings { warnings.removeFirst() }
    }

    mutating func close(_ now: ClientTime) {
        guard let last = warnings.last else {
            note = nil
            return
        }
        guard now.uptime - last.at >= Self.settleSeconds else { return }
        warnings.removeLast()
        // The one under it is shown from now.
        if !warnings.isEmpty { warnings[warnings.count - 1].at = now.uptime }
    }

    mutating func tick(_ now: ClientTime) {
        if let note, now.uptime - note.at >= Self.noteSeconds { self.note = nil }
    }
}
