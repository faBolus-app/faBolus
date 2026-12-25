import RemoteClient
import RemoteContent
import RemoteProtocol
import faBolusCore

/// The words only the Mac says: its menu bar's bolus, its link, and why a reviewed dose can't go.
extension BolusWords {
    public static func block(_ block: ArmedDose.Block, noPumpScreen: Bool) -> String {
        switch block {
        case .expired: return "This was reviewed over 2 minutes ago. Go back and review it again."
        case .changed: return "Something behind this dose has changed. Go back and review it again."
        case .start(let start): return start.text(noPumpScreen: noPumpScreen)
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
}
