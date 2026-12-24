import PumpScript
import PumpSession

/// A second way to the scripted pump: through a watch that holds its pairing. There is none here. faBolusPebble's
/// checks put their own file in this one's place, with the watch's real code in it, and run the suites that read the
/// pump over again.
@MainActor
func linkThroughWatch(to transport: ScriptedTransport, _ model: TestPump) -> (any WatchHeldPump)? { nil }
