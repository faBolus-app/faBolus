import RemoteClient
import RemoteProtocol
import faBolusCore

/// What a remote says about a bolus, wherever it was started.
public enum BolusWords {
    public enum Tone: Sendable, Equatable { case going, done, warning, bad }

    public struct Line: Sendable, Equatable {
        public var text: String
        public var tone: Tone

        public init(text: String, tone: Tone) {
            self.text = text
            self.tone = tone
        }
    }

    private static func units(_ milliunits: Int?) -> String {
        milliunits.map { " " + formatUnits(Double($0) / 1000) } ?? ""
    }

    /// The line over the bolus button: what this remote's request is doing, or the bolus going from anywhere else,
    /// or how this remote's ended. A result is said for a minute; one the user has to read or answer stays until another
    /// bolus goes. `nil` with nothing to say.
    @MainActor public static func line(_ client: RemoteClient) -> Line? {
        let active = client.status?.payload.activeBolus
        if let sent = client.sent,
            sent.isGoing || (active == nil && (sent.needsUser || sent.changedRecently(client.now))),
            let line = line(sent, client.facts, noPumpScreen: noPumpScreen(client))
        {
            return line
        }
        guard let active else { return nil }
        let live = client.contact.isLive(now: client.now)
        let what = active.extended == nil ? "Delivering" : "Extended"
        let left = active.extended.flatMap { remaining(active.startedAt, $0.durationSeconds, client.facts) }
        // What the phone last said, some time ago: it may have ended, or may still be going.
        return Line(
            text: (live ? what : "Was \(what.lowercased())") + units(active.requestedMilliunits)
                + (left.map { " · \($0)" } ?? ""),
            tone: live ? .going : .warning)
    }

    public static func line(_ sent: SentBolus, _ facts: ClientFacts, noPumpScreen: Bool) -> Line? {
        let dose = units(sent.requestedMilliunits)
        switch sent.stage {
        case .sending: return Line(text: "Sending\(dose)", tone: .going)
        case .notSent: return Line(text: "iPhone not connected. Nothing was sent.", tone: .bad)
        case .noAnswer:
            return Line(
                text: noPumpScreen
                    ? "No answer from the iPhone. Check the last bolus in faBolus before dosing again."
                    : "No answer from the iPhone. Check the pump before dosing again.", tone: .warning)
        case .phone(.received), .phone(.accepted): return Line(text: "Starting\(dose)", tone: .going)
        case .phone(.delivering):
            guard let extended = sent.payload.extended else { return Line(text: "Delivering\(dose)", tone: .going) }
            let started = facts.status?.payload.activeBolus?.startedAt
            let left = started.flatMap { remaining($0, extended.durationSeconds, facts) }
            return Line(text: "Extended\(dose)" + (left.map { " · \($0)" } ?? ""), tone: .going)
        case .phone(.delivered):
            return Line(text: "Delivered\(units(sent.deliveredMilliunits ?? sent.requestedMilliunits))", tone: .done)
        case .phone(.stopped):
            return Line(
                text: "Stopped" + (sent.deliveredMilliunits.map { " ·\(units($0)) delivered" } ?? ""), tone: .warning)
        case .phone(.refused), .phone(.failed):
            if sent.cancelled { return Line(text: "Cancelled. Nothing was delivered.", tone: .warning) }
            return Line(text: sent.message ?? "Not delivered", tone: sent.confirm.isEmpty ? .bad : .warning)
        case .phone(.unknown): return Line(text: sent.message ?? "Outcome unknown", tone: .warning)
        }
    }

    /// This remote's request on a screen of its own, as the iPhone's Live Activity has it: where it stands, and what there
    /// is to add.
    public struct Result: Sendable, Equatable {
        public var headline: String
        public var detail: String?
        public var tone: Tone
    }

    public static func result(_ sent: SentBolus, _ facts: ClientFacts, noPumpScreen: Bool) -> Result {
        let dose = sent.requestedMilliunits.map { formatUnits(Double($0) / 1000) }
        // Said whole in one line elsewhere: here its first words are the headline already.
        let said = line(sent, facts, noPumpScreen: noPumpScreen)?.text
        let check = noPumpScreen ? "Check it in faBolus before dosing again." : "Check the pump before dosing again."
        switch sent.stage {
        case .sending: return Result(headline: "Sending…", detail: dose, tone: .going)
        case .notSent:
            return Result(headline: "Not sent", detail: "The iPhone isn't connected. Nothing was sent.", tone: .bad)
        case .noAnswer:
            return Result(
                headline: "No answer", detail: "The iPhone didn't say what became of it. \(check)", tone: .warning)
        case .phone(.received), .phone(.accepted): return Result(headline: "Starting…", detail: dose, tone: .going)
        case .phone(.delivering): return Result(headline: "Delivering…", detail: dose, tone: .going)
        case .phone(.delivered):
            return Result(
                headline: "Delivered",
                detail: (sent.deliveredMilliunits ?? sent.requestedMilliunits).map {
                    formatUnits(Double($0) / 1000) + " delivered"
                },
                tone: .done)
        case .phone(.stopped):
            return Result(
                headline: "Stopped",
                detail: sent.deliveredMilliunits.map { formatUnits(Double($0) / 1000) + " delivered" }, tone: .warning)
        case .phone(.refused), .phone(.failed):
            if sent.cancelled {
                return Result(headline: "Cancelled", detail: "Nothing was delivered.", tone: .warning)
            }
            return Result(headline: "Not delivered", detail: sent.message, tone: .bad)
        case .phone(.unknown): return Result(headline: "Outcome unknown", detail: said ?? check, tone: .warning)
        }
    }

    /// In a few words, on the way to another bolus.
    public static func unresolved(noPumpScreen: Bool) -> String {
        noPumpScreen
            ? "The last bolus may have gone in. Check it in faBolus."
            : "The last bolus may have gone in. Check the pump."
    }

    public static func remaining(_ startedAt: Int, _ seconds: Int, _ facts: ClientFacts) -> String? {
        guard let status = facts.status else { return nil }
        let left = seconds - status.age(of: startedAt, now: facts.now)
        return left > 0 ? "\(formatDuration(Double(left))) left" : nil
    }

    /// A cancel is on its way and nothing is wrong with it so far: the button says so, and there is nothing to add. Past
    /// that, it can be cancelled again.
    @MainActor public static func isCancelling(_ client: RemoteClient) -> Bool {
        guard case .sent = client.cancel else { return false }
        return client.contact.isLive(now: client.now) && !client.cancelIsSlow
    }

    /// Under the Cancel button, while a cancel is on its way or didn't go.
    @MainActor public static func cancelNote(_ client: RemoteClient) -> String? {
        let stop = noPumpScreen(client) ? "Cancel it in faBolus on the iPhone." : "Stop it on the pump."
        switch client.cancel {
        case .notSent: return "The cancel wasn't sent. \(stop)"
        case .sent where !client.contact.isLive(now: client.now): return "The cancel may not have arrived. \(stop)"
        case .sent where client.cancelIsSlow:
            return noPumpScreen(client)
                ? "Not stopped yet. The iPhone is still asking the pump." : "Not stopped yet. Use the pump."
        case .sent: return "Cancelling"
        case nil: return nil
        }
    }

    /// The most serious first, and otherwise in the phone's order.
    public static func bySeverity(_ alerts: [AlertItem]) -> [AlertItem] {
        alerts.enumerated().sorted { ($1.element.severity.rank, $0.offset) < ($0.element.severity.rank, $1.offset) }
            .map(\.element)
    }

    /// The alert to put in front of the user.
    public static func topAlert(_ alerts: [AlertItem]) -> AlertItem? { bySeverity(alerts).first }

    @MainActor public static func noPumpScreen(_ client: RemoteClient) -> Bool {
        client.status?.payload.noPumpScreen ?? false
    }

    /// Beside an alert, after a clear or an answer.
    public static func note(_ note: MirroredAlerts.Note, noPumpScreen: Bool) -> String {
        switch note {
        case .sending: return "Sending"
        case .notSent: return "Not sent. Try again."
        case .refused: return noPumpScreen ? "The pump refused it" : "The pump didn't clear it"
        case .unsupported: return noPumpScreen ? "Can't be cleared yet" : "Clear it on the pump"
        case .unconfirmed: return "The pump didn't answer"
        }
    }
}
