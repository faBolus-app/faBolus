import RemoteClient
import RemoteContent
import RemoteProtocol
import faBolusCore

/// The bolus button: Cancel while a bolus can be cancelled, Bolus when one may start, and otherwise why not.
public struct BolusButton: Sendable, Equatable {
    public enum Start: Sendable, Equatable {
        case bolus
        /// Opens the review of a bolus whose outcome is unknown.
        case review
        /// The pump delivers nothing now. It still opens the entry, which says so again.
        case suspended(String)
        /// Something was asked of the phone, or couldn't be.
        case asking(String)
        case blocked(String)
        /// Set on the iPhone: no button at all, only the words.
        case readOnly
    }

    public struct Cancel: Sendable, Equatable {
        public var label: String
        /// In place of the label, when there's something to say about the cancel or the bolus.
        public var hint: String?
    }

    /// `nil` while Cancel has the whole button.
    public var start: Start?
    public var cancel: Cancel?

    /// Both apply at once: a bolus may start beside an extended one's later part, or an unknown outcome on a pump with no
    /// screen can be reviewed and cancelled.
    public var isSplit: Bool { start != nil && cancel != nil }

    @MainActor static func of(_ client: RemoteClient, asked: String?) -> BolusButton {
        let block = client.startBlock
        let reviewable = client.reviewOffered
        var button = BolusButton()
        if client.canCancel {
            button.cancel = Cancel(
                label: BolusWords.isCancelling(client) ? "Cancelling" : "Cancel", hint: hint(client))
            guard block == nil || reviewable else { return button }
        }
        if reviewable {
            button.start = .review
        } else if block == nil {
            button.start = WatchWords.suspended(client.facts, short: true).map(Start.suspended) ?? .bolus
        } else if let asked {
            button.start = .asking(asked)
        } else if let block {
            button.start =
                block == .readOnly || block == .phone(.readOnly) ? .readOnly : .blocked(WatchWords.block(block))
        }
        return button
    }

    @MainActor private static func hint(_ client: RemoteClient) -> String? {
        if client.cancelIsSlow {
            return BolusWords.noPumpScreen(client) ? "Not stopped yet. Still asking" : "Not stopped yet. Use the pump"
        }
        // Shown by an old status with the phone quiet since: it may have ended. Cancel still tries.
        guard client.sent?.isGoing != true, client.status?.payload.activeBolus != nil,
            !client.contact.isLive(now: client.now)
        else { return nil }
        return "Cancel · bolus status old"
    }
}
