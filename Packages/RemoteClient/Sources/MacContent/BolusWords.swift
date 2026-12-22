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
        let what =
            active.extended == nil
            ? "Delivering\(units(active.requestedMilliunits))" : "Extended\(units(active.requestedMilliunits))"
        let left = active.extended.flatMap { remaining(active.startedAt, $0.durationSeconds, client.facts) }
        // What the phone last said, some time ago: it may have ended, or may still be going.
        return Line(
            text: (live ? what : "Was " + what.lowercased()) + (left.map { " · \($0)" } ?? ""),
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

    static func remaining(_ startedAt: Int, _ seconds: Int, _ facts: ClientFacts) -> String? {
        guard let status = facts.status else { return nil }
        let left = seconds - status.age(of: startedAt, now: facts.now)
        return left > 0 ? "\(formatDuration(Double(left))) left" : nil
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
