import Testing
import faBolusCore

@testable import faBolusDesign

/// What VoiceOver says for the Exercise and Sleep mark: the wand's version names who started it, and the plain one,
/// where it speaks, names only the activity.
struct ControlIQAutomationMarkTests {
    @Test func theLabelsNameTheActivity() {
        #expect(ControlIQAutomationMark.plainLabel(.sleep) == "Sleep")
        #expect(ControlIQAutomationMark.plainLabel(.exercise) == "Exercise")
        #expect(ControlIQAutomationMark.label(.sleep) == "Sleep started by a Focus or Shortcut")
        #expect(ControlIQAutomationMark.label(.exercise) == "Exercise started by a Focus or Shortcut")
    }
}
