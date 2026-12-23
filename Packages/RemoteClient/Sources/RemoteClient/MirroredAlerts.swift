import RemoteProtocol

/// The alerts the phone holds, mirrored. The phone is the authority: the list is its latest status's, less one the
/// pump has just confirmed cleared, until the phone's next reads catch up.
public struct MirroredAlerts: Sendable, Hashable {
    /// The latest clear or answer this side sent, for a line beside the alert.
    public enum Note: Sendable, Hashable {
        case sending
        case notSent
        case refused, unsupported, unconfirmed
    }

    public private(set) var items: [AlertItem] = []
    public private(set) var notes: [String: Note] = [:]
    private var listed: [AlertItem] = []
    /// Announced already. An alert that leaves the list leaves this too, so one that comes back is announced again.
    private var announced: Set<String> = []
    private var cleared: [String: ClientTime] = [:]
    private var waiting: [String: String] = [:]

    /// The status sent right after a clear can come before the pump's next alert read and still list the alert.
    static let clearedSeconds = 60

    public init() {}

    /// Takes the status's list. Returns the alerts to announce: new ones the phone says should alert.
    mutating func update(_ list: [AlertItem], now: ClientTime) -> [AlertItem] {
        listed = list
        let ids = Set(list.map(\.id))
        let fresh = list.filter { !announced.contains($0.id) }
        announced = ids
        cleared = cleared.filter { ids.contains($0.key) }
        notes = notes.filter { ids.contains($0.key) }
        refresh(now: now)
        return fresh.filter { $0.intent == .alert && cleared[$0.id] == nil }
    }

    /// Lists again an alert whose clear the phone still hasn't confirmed by leaving it out.
    mutating func refresh(now: ClientTime) {
        cleared = cleared.filter { now.seconds(since: $0.value) < Self.clearedSeconds }
        items = listed.filter { cleared[$0.id] == nil }
    }

    mutating func sending(_ alertId: String, requestId: String) {
        notes[alertId] = .sending
        waiting[requestId] = alertId
    }

    /// An answer the phone sends no reply to has reached it.
    mutating func arrived(_ requestId: String) {
        guard let alertId = waiting.removeValue(forKey: requestId) else { return }
        notes[alertId] = nil
    }

    /// It never reached the phone.
    mutating func failed(_ requestId: String) {
        guard let alertId = waiting.removeValue(forKey: requestId) else { return }
        notes[alertId] = .notSent
    }

    mutating func apply(_ answer: DismissResultPayload, now: ClientTime) {
        guard waiting.removeValue(forKey: answer.requestId) == answer.alertId else { return }
        switch answer.result {
        case .cleared:
            cleared[answer.alertId] = now
            notes[answer.alertId] = nil
        case .notFound: notes[answer.alertId] = nil
        case .refused: notes[answer.alertId] = .refused
        case .unsupported: notes[answer.alertId] = .unsupported
        case .unconfirmed: notes[answer.alertId] = .unconfirmed
        }
        refresh(now: now)
    }
}
