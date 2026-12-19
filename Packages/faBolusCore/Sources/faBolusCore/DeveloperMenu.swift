#if DEBUG
import Foundation

/// DEBUG builds only: the Debug menu's override of Tandem's API window for a Mobi, as Tandem's developer menu has
/// one (a lowest and a highest version, and a switch that lifts the window). Off by default; it applies to
/// connecting and delivering alike, since faBolus and TandemKit both take the window from it.
public struct MobiAPIWindowOverride: Sendable, Hashable, Codable {
    /// The lowest version connected to; nil keeps Tandem's.
    public var minimum: PumpAPIVersion?
    /// The highest version connected to, itself included; nil keeps Tandem's (below 4.0).
    public var maximum: PumpAPIVersion?
    /// No window at all: every version connects.
    public var unrestricted: Bool

    public init(minimum: PumpAPIVersion? = nil, maximum: PumpAPIVersion? = nil, unrestricted: Bool = false) {
        self.minimum = minimum
        self.maximum = maximum
        self.unrestricted = unrestricted
    }

    /// Anything differs from Tandem's window.
    public var overrides: Bool { unrestricted || minimum != nil || maximum != nil }

    /// The window in force, nil for none. A highest version below the lowest leaves an empty window: nothing
    /// connects, rather than a window turned inside out.
    public var window: Range<PumpAPIVersion>? {
        if unrestricted { return nil }
        let tandem = PumpCapabilities.mobiAPIWindow
        let lower = minimum ?? tandem.lowerBound
        let upper = maximum.map { PumpAPIVersion(major: $0.major, minor: $0.minor + 1) } ?? tandem.upperBound
        return lower..<Swift.max(lower, upper)
    }

    /// The versions the pickers offer: the ones TandemKit and pumpX2 name.
    public static let versions: [PumpAPIVersion] = [
        (2, 1), (2, 5), (3, 0), (3, 1), (3, 2), (3, 4), (3, 5), (3, 6), (3, 8), (3, 11), (4, 0)
    ].map { PumpAPIVersion(major: $0.0, minor: $0.1) }
}

/// DEBUG builds only: Tandem's Mobi app's developer-menu writes that faBolus's Debug menu sends. Its fourth, Fill
/// Pump History Logs (CreateHistoryLog), is never sent: Tandem's app frames it in native code no record shows.
public enum DeveloperWrite: String, Sendable, Hashable, CaseIterable {
    /// FactoryResetB, with Tandem's key, the pump's serial and shelf mode off.
    case factoryReset
    /// ActivateShelfMode.
    case shelfMode
    /// TipsControlGenericTest, as the battery-level override or with six parameters of the user's.
    case testRequest

    /// The API version below which Tandem's app refuses it. Tandem's own factory-reset check compares major and
    /// minor apart (so 4.0 fails it); faBolus compares the version, as TandemKit does.
    public var minimumAPI: PumpAPIVersion? {
        switch self {
        case .factoryReset: return PumpAPIVersion(major: 3, minor: 3)
        case .shelfMode: return PumpAPIVersion(major: 3, minor: 0)
        case .testRequest: return nil
        }
    }

    /// The pump's version is known and not below the floor.
    public func meetsMinimumAPI(_ api: PumpAPIVersion?) -> Bool {
        guard let floor = minimumAPI else { return true }
        guard let api else { return false }
        return api >= floor
    }
}

/// DEBUG builds only: the test-firmware request's parameters (TipsControlGenericTest: six numbers, the first
/// naming the test).
public struct DeveloperTestRequest: Sendable, Hashable {
    public let parameters: [UInt32]

    /// Six parameters in a form Tandem's Mobi app sends, or nil: a test type from 1 to 4, and for the battery
    /// override (1) a charge within its range. TandemKit refuses any other, so faBolus never offers one.
    public init?(parameters: [UInt32]) {
        guard parameters.count == 6, Self.testTypes.contains(parameters[0]) else { return nil }
        if parameters[0] == Self.batteryOverrideTest {
            guard parameters[1] <= UInt32(Self.batteryPercentRange.upperBound) else { return nil }
        }
        self.parameters = parameters
    }

    /// The tests Tandem's Mobi app names: 1 the battery override, 2 a junk history record, 3 the history log's
    /// sequence number reset, 4 its status reply corrupted.
    public static let testTypes: ClosedRange<UInt32> = 1...4

    /// The battery charge Tandem's app's override slider offers, percent, and its delay, seconds.
    public static let batteryPercentRange: ClosedRange<Int> = 0...101
    public static let delaySecondsRange: ClosedRange<Int> = 0...180
    /// The first parameter of the battery-level override.
    static let batteryOverrideTest: UInt32 = 1

    /// The battery-level override, as Tandem's app sends it: test 1, the percent, the delay, then zeros. Nil
    /// outside its ranges.
    public static func batteryOverride(percent: Int, delaySeconds: Int) -> DeveloperTestRequest? {
        guard batteryPercentRange.contains(percent), delaySecondsRange.contains(delaySeconds) else { return nil }
        return DeveloperTestRequest(
            parameters: [batteryOverrideTest, UInt32(percent), UInt32(delaySeconds), 0, 0, 0])
    }

    /// The bit of the pump's control features (feature set 2) that marks the test as available, which Tandem's app
    /// checks first. Which bit it is isn't in anything faBolus has read, so it is nil and no test request is sent.
    public static let featureBit: Int? = nil
}

/// DEBUG builds only: why a developer write wasn't sent.
public enum DeveloperWriteRefusal: Sendable, Hashable {
    /// No Mobi connected, or the developer writes aren't turned on for this launch.
    case notOffered
    /// The pump's API is below the write's floor, or unknown.
    case pumpTooOld
    /// A bolus is going or a dose is being prepared: the write would wait behind it.
    case bolusUnderway
    /// Another developer write is still out.
    case anotherWriteUnderway
    /// TandemKit won't send the request in this form: faBolus's check and its disagree.
    case notBuilt
    /// The pump didn't answer the read the write is checked against.
    case checkNotRead
    /// Insulin is running: a factory reset needs it stopped.
    case insulinRunning
    /// The pump's serial isn't known, or the one typed isn't it.
    case serialMismatch
    /// The test request: which feature bit marks it isn't known.
    case testFeatureUnknown
    /// The test request: the pump doesn't report the test feature.
    case testFeatureOff
}

/// DEBUG builds only: the Debug menu's words for the developer writes and overrides.
public enum DeveloperMenuCopy {
    public static let writesSwitch = "Send Tandem's developer writes"
    public static let writesFooter =
        "Lets the buttons below send the writes Tandem's Mobi app keeps in its hidden developer menu, to a Mobi only. "
        + "Takes effect when the app is reopened."
    public static let writesOffReason = "Turn on the developer writes above, reopen faBolus, and connect a Mobi."

    public static let factoryReset = "Factory reset"
    public static let factoryResetQuestion = "Erase this pump?"
    public static let factoryResetDetail =
        "The pump goes back to its factory state, losing its profiles, settings and pairings, and faBolus forgets "
        + "it. Insulin must be stopped. Type the pump's serial number to go on."
    public static let factoryResetSerialPrompt = "Serial number"
    public static let factoryResetConfirm = "Erase the Pump"
    public static let factoryResetDone =
        "The pump took the reset, and faBolus has forgotten it. Restart the pump before pairing it again."

    public static let shelfMode = "Shelf mode"
    public static let shelfModeQuestion = "Put the pump into shelf mode?"
    public static let shelfModeDetail =
        "The pump goes into its storage state. What a Mobi does there, and how it leaves it, isn't on record."
    public static let shelfModeConfirm = "Start Shelf Mode"
    public static let shelfModeDone = "The pump took shelf mode."

    public static let testRequests = "Test-firmware requests"
    public static let testRequestsFooter =
        "Only Tandem's test firmware takes these. Some tests reset or damage the pump's history log."
    public static let batteryOverride = "Battery level override"
    public static let batteryPercent = "Battery"
    public static let delay = "Delay"
    public static let genericTest = "Test with six parameters"
    public static let send = "Send"
    public static let genericTestForm =
        "The first number picks the test, 1 to 4; with 1, the second is a battery level of 101 or less."
    public static let testRequestDone = "The pump took the test request."

    public static let fillHistoryLogs = "Fill the pump's history log"
    public static let fillHistoryLogsUnavailable =
        "Not offered. Tandem's app builds this request in code nobody has read, so how a pump expects it is unknown, "
        + "and faBolus never sends it."

    /// Why a write wasn't sent.
    public static func refused(_ refusal: DeveloperWriteRefusal, _ write: DeveloperWrite) -> String {
        switch refusal {
        case .notOffered: return writesOffReason
        case .pumpTooOld:
            let floor = write.minimumAPI.map { "\($0.major).\($0.minor)" } ?? "?"
            return "Tandem's app sends this only to a pump at API \(floor) or later."
        case .bolusUnderway: return "Not while a bolus is going or being set up. Nothing was sent."
        case .anotherWriteUnderway: return "Wait for the last one to finish. Nothing was sent."
        case .notBuilt: return "TandemKit won't send it with these values. Nothing was sent."
        case .checkNotRead: return "The pump didn't answer the check made first. Nothing was sent."
        case .insulinRunning: return "Stop insulin first. Nothing was sent."
        case .serialMismatch: return "That isn't this pump's serial number. Nothing was sent."
        case .testFeatureUnknown:
            return "faBolus doesn't know which of the pump's feature bits marks the test, so it sends no test request."
        case .testFeatureOff: return "This pump doesn't report the test feature. Nothing was sent."
        }
    }

    /// How a sent write went.
    public static func sent(_ outcome: PumpWriteOutcome, _ write: DeveloperWrite) -> String {
        switch outcome {
        case .accepted:
            switch write {
            case .factoryReset: return factoryResetDone
            case .shelfMode: return shelfModeDone
            case .testRequest: return testRequestDone
            }
        case .refused: return "The pump said no."
        case .unconfirmed: return "No clear answer came back, so whether the pump took it is unknown."
        case .notSent: return "Nothing was sent."
        }
    }

    public static let apiWindow = "Mobi API window"
    public static let apiWindowFooter =
        "Connects to and delivers to a Mobi outside Tandem's window (3.8 up to below 4.0). Takes effect when the app "
        + "is reopened; the dashboard shows the window while it's changed."
    public static let apiMinimum = "Lowest"
    public static let apiMaximum = "Highest"
    public static let apiUnrestricted = "Any version"
    public static let tandems = "Tandem's"

    /// The dashboard's line while the window is overridden.
    public static func windowInForce(_ window: Range<PumpAPIVersion>?) -> String {
        guard let window else { return "Every Mobi API version connects (Debug menu)." }
        if window.isEmpty { return "No Mobi API version connects (Debug menu)." }
        let last = window.upperBound
        return "Mobi API \(window.lowerBound.major).\(window.lowerBound.minor) up to below \(last.major).\(last.minor) "
            + "(Debug menu)."
    }
}
#endif
