import faBolusCore

/// Something outside the alert and dose paths that reflects what the phone knows: the Hue lights now, and
/// any later reader (another smart-home bridge, say) the same way. The app tells every reader the same
/// `PhoneStatus` on each change and every minute, so all of them see one judgment of the glucose and the
/// alert conditions, taken from the alert engine whatever the notification settings.
///
/// A reader is told, never waited on: `statusChanged` returns at once and hands any slow work to its own
/// task. Nothing a reader does reaches back into the app, the alerts or the pump. To add one, build it in
/// its own package against faBolusCore's `PhoneStatus`, and list it in `AppModel.statusReaders`.
@MainActor
public protocol PhoneStatusReader: AnyObject {
    /// Called once, at the end of the launch.
    func start()
    func statusChanged(_ status: PhoneStatus)
    /// An orderly stop (tests, and the debug mock's switch).
    func stop()
}
