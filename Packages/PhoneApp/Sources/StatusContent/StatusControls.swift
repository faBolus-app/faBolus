import Foundation
import faBolusCore

/// The switches faBolus offers outside the app: in Control Center, on the Lock Screen, for the Action button, and on an
/// Apple Watch, whose taps run on the iPhone.
public enum StatusControl: String, Sendable, CaseIterable {
    case quiet, exercise, sleep

    var activity: ControlIQActivity? {
        switch self {
        case .quiet: return nil
        case .exercise: return .exercise
        case .sleep: return .sleep
        }
    }
}

/// What those switches show, saved by the app for the widget extension that draws them.
public struct ControlsState: Codable, Sendable, Equatable {
    /// Exercise and Sleep, as far as faBolus may start and stop them from a control.
    public enum Activities: Codable, Sendable, Equatable {
        /// The paired pump switches them itself, or there is none.
        case notOnThisPump
        /// Focus and Shortcuts may not start them (`AppSettings.controlIQFollowsFocus`).
        case notAllowed
        case notKnown
        /// What the pump last reported, current until then.
        case reported(ControlIQActivity, until: Date)
    }

    public var isQuiet: Bool
    /// When quiet mode ends by itself.
    public var quietUntil: Date?
    public var activities: Activities

    public init(isQuiet: Bool = false, quietUntil: Date? = nil, activities: Activities = .notKnown) {
        self.isQuiet = isQuiet
        self.quietUntil = quietUntil
        self.activities = activities
    }

    /// One switch as it is drawn. A report gone old is never drawn as on or off: it says that it isn't known.
    public struct Shown: Sendable, Equatable {
        public var isOn: Bool
        public var text: String

        public init(isOn: Bool, text: String) {
            self.isOn = isOn
            self.text = text
        }
    }

    public func shown(_ control: StatusControl, at now: Date) -> Shown {
        guard let wanted = control.activity else { return Self.shown(isQuiet && quietUntil.map { now < $0 } ?? true) }
        switch activities {
        case .notOnThisPump: return Shown(isOn: false, text: "Use the pump")
        case .notAllowed: return Shown(isOn: false, text: "Off in faBolus")
        case .notKnown: return Shown(isOn: false, text: "Not known")
        case .reported(let activity, let until):
            guard now < until else { return Shown(isOn: false, text: "Not known") }
            return Self.shown(activity == wanted)
        }
    }

    private static func shown(_ isOn: Bool) -> Shown { Shown(isOn: isOn, text: isOn ? "On" : "Off") }
}

extension StatusSnapshotStore {
    static let controlsKey = "controls.v1"

    public func saveControls(_ state: ControlsState) { save(state, key: Self.controlsKey) }

    public func loadControls() -> ControlsState { load(key: Self.controlsKey) ?? ControlsState() }
}

/// Where a control's tap is handed to the app, as `LiveActivityActions` hands on the Live Activity's: the app sets `handler`
/// at launch, and iOS runs the tap in the app's process.
@MainActor
public enum StatusControlActions {
    public enum Failure: Error, Sendable, Equatable {
        /// No app model yet, as before the first unlock.
        case notReady
        /// What it asked for didn't happen, in words.
        case refused(String)
    }

    /// Throws `Failure.refused` when it didn't happen, so the switch goes back to what is.
    public static var handler: (@MainActor (StatusControl, _ on: Bool) async throws -> Void)?

    public static func run(_ control: String, on: Bool) async throws {
        guard let control = StatusControl(rawValue: control), let handler else { throw Failure.notReady }
        try await handler(control, on)
    }
}
