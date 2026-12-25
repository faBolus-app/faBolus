/// Asks the watch whether whoever holds it may bolus: its passcode was entered and it hasn't left the wrist since, or the
/// passcode is entered now.
@MainActor
public protocol WearerCheck: AnyObject {
    /// The watch has a passcode. Without one it can't tell its wearer from anyone else, so nothing is ever sent.
    var isPossible: Bool { get }
    /// Asks, showing the passcode only when the watch needs it. `answer` is called once, or not at all after `stop`.
    func ask(_ answer: @escaping @MainActor (Bool) -> Void)
    /// The dose it was asked for is no longer being confirmed.
    func stop()
}
