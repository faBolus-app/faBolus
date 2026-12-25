import LocalAuthentication
import WatchContent

/// watchOS's own check: yes at once while the watch has been on the wrist since its passcode was entered, and otherwise
/// once the passcode is entered on the screen it brings up. With wrist detection off that is before every bolus.
@MainActor
final class PasscodeCheck: WearerCheck {
    private static let policy = LAPolicy.deviceOwnerAuthenticationWithWristDetection
    private var context: LAContext?

    var isPossible: Bool { LAContext().canEvaluatePolicy(Self.policy, error: nil) }

    func ask(_ answer: @escaping @MainActor (Bool) -> Void) {
        // A new one each time: a context remembers the yes it was given.
        let context = LAContext()
        self.context = context
        context.evaluatePolicy(Self.policy, localizedReason: "Send this bolus") { mayBolus, _ in
            Task { @MainActor in answer(mayBolus) }
        }
    }

    func stop() {
        context?.invalidate()
        context = nil
    }
}
