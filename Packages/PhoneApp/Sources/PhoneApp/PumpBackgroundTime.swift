#if canImport(UIKit)
import TandemBLE
import UIKit

/// Background time for a link (`beginBackgroundTask`); iOS gives about 30 s. For the pump's, a reconnect
/// cooldown that starts in the background is waited out instead of the app being suspended with no pending
/// connect: 30 s is the longest cooldown, and if the time ends sooner the link connects at once. For the
/// watch's, see `WatchAlertBackgroundTime`; an upload's ends with it, and the rest goes after the next sync.
@MainActor
final class PumpBackgroundTime: LinkBackgroundTime {
    private let name: String

    init(name: String = "pump reconnect cooldown") { self.name = name }

    func begin(ending: @escaping @MainActor () -> Void) -> (any LinkClockToken)? {
        let hold = Hold()
        // Held strongly: the link lets go of its token inside `ending`, and an expired task that isn't
        // ended gets the app terminated.
        hold.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            ending()
            hold.cancel()
        }
        return hold.id == .invalid ? nil : hold
    }

    final class Hold: LinkClockToken {
        var id: UIBackgroundTaskIdentifier = .invalid

        func cancel() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
}
#endif
