import Foundation
import Testing
@testable import faBolusCore

/// The rules for Exercise and Sleep from a Shortcut: the Actions switch's checks in its order, no write for an
/// activity already as asked, done only on the pump's read after, and the words for each.
@Suite struct ControlIQShortcutTests {
    private func change(_ outcome: PumpWriteOutcome, _ after: ControlIQActivity?) -> ControlIQActivityChange {
        ControlIQActivityChange(outcome: outcome, after: after.map { ControlIQStatus(isEnabled: true, activity: $0) })
    }

    @Test func theChecksAreTheSwitchsInItsOrder() {
        #expect(ControlIQShortcut.notSent(enabled: true, connected: true, closed: nil, allowed: true) == nil)
        // Off in faBolus comes first: nothing else matters until the user turns it on.
        #expect(
            ControlIQShortcut.notSent(enabled: false, connected: false, closed: .controlIQOff, allowed: false)
                == .automationOff)
        #expect(
            ControlIQShortcut.notSent(enabled: true, connected: false, closed: .controlIQOff, allowed: false)
                == .notConnected)
        #expect(
            ControlIQShortcut.notSent(enabled: true, connected: true, closed: .noCGMSession, allowed: false)
                == .closed(.noCGMSession))
        #expect(ControlIQShortcut.notSent(enabled: true, connected: true, closed: nil, allowed: false) == .notAllowed)
    }

    @Test func anActivityAlreadyAsAskedIsNotSent() {
        #expect(ControlIQShortcut.already(.sleep, on: true, reported: .sleep))
        #expect(!ControlIQShortcut.already(.sleep, on: true, reported: .exercise))
        #expect(ControlIQShortcut.already(.sleep, on: false, reported: .normal))
        #expect(ControlIQShortcut.already(.exercise, on: false, reported: .sleep))
        #expect(!ControlIQShortcut.already(.exercise, on: false, reported: .exercise))
        // Not read: never taken as already.
        #expect(!ControlIQShortcut.already(.sleep, on: false, reported: nil))
    }

    /// Done needs the pump's acceptance and its read after showing what was asked.
    @Test func doneNeedsTheReadAfter() {
        #expect(ControlIQShortcut.outcome(.sleep, on: true, change: change(.accepted, .sleep)).succeeded)
        #expect(ControlIQShortcut.outcome(.sleep, on: false, change: change(.accepted, .normal)).succeeded)
        #expect(!ControlIQShortcut.outcome(.sleep, on: true, change: change(.accepted, .normal)).succeeded)
        #expect(!ControlIQShortcut.outcome(.sleep, on: true, change: change(.accepted, nil)).succeeded)
        #expect(!ControlIQShortcut.outcome(.sleep, on: true, change: change(.unconfirmed, .sleep)).succeeded)
        #expect(!ControlIQShortcut.outcome(.sleep, on: true, change: change(.refused, nil)).succeeded)
        #expect(!ControlIQShortcut.outcome(.sleep, on: true, change: change(.notSent, nil)).succeeded)
        #expect(ControlIQShortcut.Outcome.already.succeeded)
    }

    /// Only a run that didn't do what it asked posts a notice; done and already go to the logbook alone.
    @Test func onlyAFailureIsANotice() {
        #expect(!ControlIQShortcut.outcome(.sleep, on: true, change: change(.accepted, .sleep)).isFailure)
        #expect(!ControlIQShortcut.Outcome.already.isFailure)
        #expect(ControlIQShortcut.Outcome.notSent(.automationOff).isFailure)
        #expect(ControlIQShortcut.Outcome.notSent(.notConnected).isFailure)
        #expect(ControlIQShortcut.outcome(.sleep, on: true, change: change(.refused, nil)).isFailure)
        #expect(ControlIQShortcut.outcome(.sleep, on: true, change: change(.unconfirmed, .sleep)).isFailure)
    }

    @Test func theWords() {
        let done = ControlIQShortcut.outcome(.exercise, on: true, change: change(.accepted, .exercise))
        #expect(ControlIQShortcutCopy.title(.exercise, on: true, outcome: done) == "Control-IQ Exercise on")
        #expect(
            ControlIQShortcutCopy.message(.exercise, on: true, outcome: done, before: .normal) == "Exercise started.")
        #expect(
            ControlIQShortcutCopy.body(.exercise, on: true, outcome: done, before: .sleep)
                == "From a Shortcut. Exercise started; Sleep is off now.")

        #expect(ControlIQShortcutCopy.title(.sleep, on: false, outcome: .already) == "Control-IQ Sleep already off")
        #expect(
            ControlIQShortcutCopy.message(.sleep, on: false, outcome: .already, before: .normal)
                == "The pump doesn't report Sleep on, so there was nothing to stop.")

        let readOnly = ControlIQShortcut.Outcome.notSent(.notAllowed)
        #expect(ControlIQShortcutCopy.title(.sleep, on: true, outcome: readOnly) == "Control-IQ Sleep not started")
        #expect(
            ControlIQShortcutCopy.message(.sleep, on: true, outcome: readOnly, before: nil)
                == "Nothing was sent: faBolus is view only on this phone.")

        let unconfirmed = ControlIQShortcut.outcome(.sleep, on: false, change: change(.unconfirmed, nil))
        #expect(
            ControlIQShortcutCopy.title(.sleep, on: false, outcome: unconfirmed) == "Control-IQ Sleep not confirmed")
        let refused = ControlIQShortcut.outcome(.sleep, on: false, change: change(.refused, nil))
        #expect(ControlIQShortcutCopy.title(.sleep, on: false, outcome: refused) == "Control-IQ Sleep not stopped")
        #expect(
            ControlIQShortcutCopy.message(.sleep, on: false, outcome: refused, before: .sleep) == "Sleep didn't stop.")
    }
}
