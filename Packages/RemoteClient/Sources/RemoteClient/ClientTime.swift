import Foundation

/// One moment on the remote's two clocks: the wall clock, which can be set, and one that only counts up, the
/// remote's sleep included.
public struct ClientTime: Sendable, Hashable {
    /// Epoch seconds.
    public var wall: Int
    /// Seconds.
    public var uptime: Double

    public init(wall: Int, uptime: Double) {
        self.wall = wall
        self.uptime = uptime
    }

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(wall)) }

    public static func system() -> ClientTime {
        ClientTime(
            wall: Int(Date().timeIntervalSince1970.rounded(.down)),
            // Counts while the Mac sleeps, unlike `systemUptime`: a value received before the sleep is as old
            // as it is on waking.
            uptime: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9)
    }

    /// Whole seconds since `earlier`: by the wall clock, or by uptime when that says longer or the wall clock
    /// has been set back past it.
    func seconds(since earlier: ClientTime) -> Int {
        max(wall - earlier.wall, Int((uptime - earlier.uptime).rounded(.down)), 0)
    }
}
