import TandemBLE

/// Keeps the app running, for as long as iOS allows, while a new alert is on its way to a connected watch. The
/// link's retries run on timers, which stop when iOS suspends the app: without this, a send that failed once
/// after a pump event waits for whatever wakes the app next.
///
/// Each alert gets the time once. One that can't get through never keeps asking.
@MainActor
final class WatchAlertBackgroundTime {
    private let time: any LinkBackgroundTime
    private var token: (any LinkClockToken)?
    private var given: Set<String> = []

    init(_ time: any LinkBackgroundTime) { self.time = time }

    /// - Parameters:
    ///   - alerts: the new alerts the link still has to deliver (`WatchLinkState.alertsOnTheirWay`).
    ///   - connected: the watch is connected; with it out of reach there's nothing to wait for.
    func follow(_ alerts: Set<String>, connected: Bool) {
        given.formIntersection(alerts)
        guard connected, !alerts.isEmpty else {
            token?.cancel()
            token = nil
            return
        }
        let new = alerts.subtracting(given)
        given = alerts
        guard token == nil, !new.isEmpty else { return }
        token = time.begin { [weak self] in self?.token = nil }
    }
}
