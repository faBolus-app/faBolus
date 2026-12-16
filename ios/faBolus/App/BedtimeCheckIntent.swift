import AppIntents
import PhoneApp
import faBolusCore

// The bedtime check as a Shortcuts action, so an automation can act on it: "When Sleep turns on → Bedtime
// Check → If Needs Attention → Send Message". It reads what faBolus has read and sends nothing to the pump,
// and running it doesn't count as the night's check: the notification and the lights follow their own
// triggers.

/// What the check found, for Shortcuts to branch on and pass along.
struct BedtimeCheckResult: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Bedtime Check Result" }

    @Property(title: "Needs Attention")
    var needsAttention: Bool

    /// A title and one line per thing to do, or that nothing needs doing.
    @Property(title: "Summary")
    var summary: String

    /// One line per thing to do.
    @Property(title: "Items")
    var items: [String]

    init() {
        needsAttention = false
        summary = ""
        items = []
    }

    init(_ report: BedtimeReport, wording: BedtimeWording = BedtimeWording()) {
        self.init()
        items = report.issues.map(wording.line)
        needsAttention = !items.isEmpty
        summary =
            needsAttention
            ? ([wording.title(report.issues)] + items).joined(separator: "\n")
            : BedtimeWording.allClearBody
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(needsAttention ? "Needs attention" : "All clear")", subtitle: "\(summary)")
    }
}

struct BedtimeCheckIntent: AppIntent {
    static var title: LocalizedStringResource { "Bedtime Check" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Checks the pump and CGM for anything likely to alert before your wake time that you can deal with \
            now, such as low insulin or a low pump battery. It works whether or not the bedtime notification is \
            on.
            """)
    }
    static var openAppWhenRun: Bool { false }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<BedtimeCheckResult> & ProvidesDialog {
        let model = try IntentHost.requireModel()
        // A run that launched the app gives the pump a few seconds to be read before saying it wasn't.
        var report = model.bedtimeReport()
        for _ in 0..<10 where report.issues.contains(where: Self.isNotRead) {
            try? await Task.sleep(for: .seconds(1))
            report = model.bedtimeReport()
        }
        let result = BedtimeCheckResult(report, wording: BedtimeWording(pump: model.pumpWording))
        return .result(value: result, dialog: "\(result.summary)")
    }

    private static func isNotRead(_ issue: BedtimeIssue) -> Bool {
        if case .notRead = issue { true } else { false }
    }
}
