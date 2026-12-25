import RemoteClient
import RemoteProtocol
import faBolusCore

/// What the panel says about the link and about a bolus, wherever it was started.
public enum BolusWords {
    public enum Tone: Sendable, Equatable { case going, done, warning, bad }

    public struct Line: Sendable, Equatable {
        public var text: String
        public var tone: Tone
    }

    private static func units(_ milliunits: Int?) -> String {
        milliunits.map { " " + formatUnits(Double($0) / 1000) } ?? ""
    }

    /// The line over the bolus button: what this Mac's request is doing, or the bolus going from anywhere else, or
    /// how this Mac's ended. A result is said for a minute; one the user has to read or answer stays until another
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

    /// This Mac's request on a screen of its own, as the iPhone's Live Activity has it: where it stands, and what there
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

    static func remaining(_ startedAt: Int, _ seconds: Int, _ facts: ClientFacts) -> String? {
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

    /// The bolus the menu bar marks, by the same rules as `line`: the phone's word on any bolus the pump is giving,
    /// whoever started it, before how this Mac's last one ended. `nil` with nothing to mark.
    /// - Parameter seen: the request whose ending the user has had in front of them, which then isn't marked. One that
    ///   may have been delivered stays marked while the phone holds the next bolus, or says nothing.
    @MainActor public static func menuBar(_ client: RemoteClient, seen: String?) -> MenuBarContent.Bolus? {
        let live = client.contact.isLive(now: client.now)
        switch client.cancel {
        case .notSent: return cancelNote(client).map { .check($0) }
        case .sent where !live || client.cancelIsSlow: return cancelNote(client).map { .check($0) }
        case .sent, nil: break
        }
        let connected = client.contact.connected
        if let sent = client.sent, sent.isGoing {
            return connected ? .going(milliunits: sent.requestedMilliunits, isCurrent: live) : nil
        }
        if let active = client.status?.payload.activeBolus {
            // From an earlier connection it may have ended long ago. An extended one goes on for hours, through the
            // minutes the phone has nothing to say, until its time is up.
            let lasts = active.extended.flatMap {
                remaining(active.startedAt, $0.durationSeconds, client.facts)
            }
            return connected
                ? .going(milliunits: active.requestedMilliunits, isCurrent: live || lasts != nil) : nil
        }
        if let sent = client.sent, sent.needsUser, sent.id != seen || mayHaveGoneIn(client),
            let line = line(sent, client.facts, noPumpScreen: noPumpScreen(client))
        {
            return .check(line.text)
        }
        // One started anywhere else, as the phone tells it.
        guard client.status?.payload.bolusBlock == .outcomeUnknown else { return nil }
        return .check(StartBlock.phone(.outcomeUnknown).text(noPumpScreen: noPumpScreen(client)))
    }

    /// This Mac's last request may have been delivered, and the phone still holds the next bolus for it, or says nothing.
    /// This side stops asking about a request long before a user may settle it on the phone or the pump, so a phone that
    /// would take the next bolus is what says it is settled.
    @MainActor public static func mayHaveGoneIn(_ client: RemoteClient) -> Bool {
        guard client.sent?.isUnresolved == true else { return false }
        guard client.contact.isLive(now: client.now), let status = client.status else { return true }
        return status.payload.bolusBlock != nil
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

    /// The connection, in a few words: what's wrong with the way to the iPhone or the pump, or that both are there.
    @MainActor public static func link(_ client: RemoteClient, paired: Bool, bluetoothProblem: String?) -> String {
        if let bluetoothProblem { return bluetoothProblem }
        guard paired else { return "No iPhone paired" }
        switch client.contact.mismatch {
        case .phoneTooOld: return StartBlock.phoneTooOld.text(noPumpScreen: false)
        case .remoteTooOld: return StartBlock.remoteTooOld.text(noPumpScreen: false)
        case nil: break
        }
        guard client.contact.connected else { return "iPhone not connected" }
        if client.configUnreadable { return StartBlock.remoteTooOld.text(noPumpScreen: false) }
        // The Bluetooth link alone says nothing about the pump: only what faBolus said just now does.
        guard client.contact.isLive(now: client.now) else { return "Waiting for faBolus on the iPhone" }
        switch client.status?.payload.pumpLink {
        case nil: return "Waiting for faBolus on the iPhone"
        case .connected: return "Pump connected"
        case .scanning, .connecting, .authenticating: return "Connecting to the pump"
        case .disconnected: return "Pump not connected"
        }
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
