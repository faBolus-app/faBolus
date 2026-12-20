import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// What the app's settings allow the session to write on its own: today only the pump's clock, which
    /// follows the phone's where the capabilities say so. The phone's read-only switch stops it. Until the app
    /// says, nothing is written.
    public func updateAccess(_ access: AccessPolicy.AccessContext) {
        managementAccess = access
    }

    /// The phone's local time on the pump's scale: seconds since 2008-01-01 00:00 in the phone's time zone, as
    /// Tandem's Mobi app's "Set to Now" builds it (UTC plus the zone's offset).
    func phoneLocalPumpTime(at date: Date) -> Int64 {
        let local =
            date.timeIntervalSince(InsulinDeliveryProfile.pumpEpoch)
            + Double(config.timeZone().secondsFromGMT(for: date))
        return Int64(local.rounded(.down))
    }

    /// Tandem's Mobi app offers "Set to Now" only while the phone's clock is between 2010 and the end of 2066.
    static let settablePhoneTimes =
        Date(timeIntervalSince1970: 1_262_304_000)...Date(timeIntervalSince1970: 3_061_065_599)

    /// The phone's local time less the pump's clock, seconds: positive when the pump is behind. Nil before the
    /// pump's clock has been read.
    var pumpClockBehind: Int64? {
        guard let anchor else { return nil }
        let now = clock()
        return phoneLocalPumpTime(at: now) - Int64(anchor.pumpTime(at: now))
    }

    /// The app follows the phone's clock on this pump and its settings allow it.
    var followsPhoneClock: Bool {
        guard var access = managementAccess, let caps = connectionCapabilities else { return false }
        access.capabilities = caps
        return AccessPolicy.evaluate(.setPumpClock, surface: .phoneUI, context: access).allowed
    }

    /// Nothing a clock change could misdate is under way: no bolus going or being prepared, and none in flight
    /// or with an unknown outcome the user hasn't cleared (the ledger's block; an unreadable ledger blocks too).
    /// The ledger's block leaves out an extended bolus's later part, which blocks no bolus all now, so one in
    /// flight is checked for too: the clock waits for a later part as for any bolus. One the user cleared may
    /// still be settled from records later, but those keep the clock they were written under, as its acceptance
    /// time does, so a change doesn't misplace them; holding off for it would stop the clock following the phone
    /// for as long as the entry is kept.
    func clockMayChange() async -> Bool {
        guard !bolusUnderway, preparingDose == 0, await ledger.block == nil else { return false }
        return await !ledger.ledger.allEntries.contains(where: \.outcome.isInFlight)
    }

    /// Starts a change when the pump's clock is off by `clockTolerance` or more and nothing holds it back.
    func clockTick(now: Uptime) {
        guard !clockChanging, followsPhoneClock, identityTrusted, onceThisConnection.contains(.settings),
            clockRetryNotBefore.map({ now >= $0 }) ?? true, !bolusUnderway, preparingDose == 0,
            Self.settablePhoneTimes.contains(clock()), let behind = pumpClockBehind,
            abs(behind) >= Int64(config.clockTolerance)
        else { return }
        clockChanging = true
        Task { await self.followPhoneTime() }
    }

    /// Sets the pump's clock to the phone's local time (ChangeTimeDate) on a pump with no screen of its own:
    /// automatically, time zone changes included. Tandem's Mobi app sets it only when the user saves it; a Mobi
    /// observes no daylight saving, so the phone's change moves it too.
    ///
    /// Guards, each because a clock write has misdated records elsewhere: never while a bolus goes or an
    /// outcome is unsettled; the pump's whole log synced first, so no record written before the change is
    /// dated by the clock after it (a pump back from shelf mode at 2008 would otherwise have its old boluses
    /// placed in the present); the clock read fresh and compared again just before the write. After it the
    /// clock is read again, and what moved is announced and logged. Any write the pump didn't refuse for certain
    /// leaves the clock unsure until it is read again, so it is read before anything signed or any history is
    /// placed (`pumpClockUnsure`).
    func followPhoneTime() async {
        defer { clockChanging = false }
        func later() { clockRetryNotBefore = uptime().addingTimeInterval(config.clockRetryAfter) }
        guard await clockMayChange() else { return later() }
        guard await historyAllHeld() else { return later() }
        guard case .reply = await exchange(TimeSinceResetRequest(), priority: .user) else { return later() }
        // In step after all: nothing to do, and nothing to wait for.
        guard let behind = pumpClockBehind, abs(behind) >= Int64(config.clockTolerance) else { return }
        // No bolus of this app's starts from here until the write has its answer (`bolusHolds`), so one can't
        // begin between the checks below and the write, or with the pump's clock moving under its preparation.
        bolusHolds += 1
        var holding = true
        func release() {
            guard holding else { return }
            holding = false
            bolusHolds -= 1
            resumeQueue()
        }
        defer { release() }
        // The awaits above let a bolus start, or the settings change.
        guard followsPhoneClock, await clockMayChange() else { return later() }
        // The pump says, on this pass, that it runs no bolus: one started on it or from Tandem's app is in no
        // ledger, and the last status read can be minutes old, or not of this connection.
        guard await pumpRunsNoBolus(), let anchor else { return later() }
        let now = clock()
        guard Self.settablePhoneTimes.contains(now) else { return later() }
        let pumpBefore = Int64(anchor.pumpTime(at: now))
        let sentAt = uptime()
        let target = phoneLocalPumpTime(at: now)
        let request = ChangeTimeDateRequest(tandemEpochTime: UInt32(clamping: target))
        sessionLog.log("setting the pump's clock: \(target - pumpBefore, privacy: .public) s")
        // Checked again when its turn comes: never sent once a bolus is being prepared or goes.
        let result = await exchange(
            request, allowing: request.operationRisk, priority: .user, notDuringBolus: true,
            longestWait: Self.managementWriteWait)
        release()
        // `finished` has already marked the clock unsure unless the pump refused it for certain.
        if case .notSent = result { return later() }
        if Self.clockWriteRefused(result) { return later() }
        // What the pump's clock says now is what moved: the time it would show had nothing changed, against
        // the time it shows. A read that doesn't come back leaves the clock unsure, read by the next signed
        // request or connection.
        guard case .reply = await exchange(TimeSinceResetRequest(), priority: .user), let after = self.anchor else {
            return later()
        }
        let elapsed = Int64(uptime().timeIntervalSince(sentAt).rounded(.down))
        let moved = Int64(after.pumpTime(at: clock())) - (pumpBefore + elapsed)
        // Half the tolerance: the clocks are compared to the second, and a write that took leaves the pump within
        // a few seconds of the phone.
        guard abs(moved) * 2 >= Int64(config.clockTolerance) else { return later() }
        let change = PumpClockChange(movedBySeconds: Int(moved), at: clock())
        await logClockChange(change)
        emit(.pumpClockSet(change))
    }

    /// The pump's clock may have moved: it is read before anything signed goes and before history is placed.
    func markClockUnsure() {
        pumpClockUnsure = true
        clockReadMissed = false
    }

    /// The pump refused a clock write for certain: an authenticated reply whose status reads, and isn't 0, or
    /// an op-77 with a defined code. Anything else that went out may have moved the clock.
    static func clockWriteRefused(_ result: RequestResult) -> Bool {
        switch result {
        case .reply(let reply):
            guard let status = (reply.message as? ChangeTimeDateResponse)?.status else { return false }
            return status != 0
        case .pumpError(let error): return error.errorCodeId != 0
        case .notSent, .unknown: return false
        }
    }

    /// Reads, now, whether the pump runs a bolus: CurrentBolusStatus, and ExtendedBolusStatus on a pump that
    /// takes an extended bolus. True only when every read came back and none names one running.
    func pumpRunsNoBolus() async -> Bool { await bolusOnPump() == false }

    /// The same reads, telling apart what `pumpRunsNoBolus` folds together: true when a read names a bolus running
    /// (an extended bolus's later part, which only ExtendedBolusStatus names, included) or the session follows
    /// one, false when every read came back naming none, and nil when a read didn't come back or can't be read.
    func bolusOnPump() async -> Bool? {
        guard case .reply(let reply) = await exchange(CurrentBolusStatusRequest(), priority: .user),
            let status = reply.message as? CurrentBolusStatusResponse
        else { return nil }
        if status.isActive || bolusUnderway { return true }
        guard connectionCapabilities.map(GatedPumpWrite.deliverExtendedBolus.hasRequiredCapability) == true else {
            return false
        }
        guard case .reply(let extended) = await exchange(ExtendedBolusStatusRequest(), priority: .user),
            let later = extended.message as? ExtendedBolusStatusResponse,
            later.cargo.count >= ExtendedBolusStatusResponse.props.size
        else { return nil }
        return later.bolusStatus != 0
    }

    /// The logbook entries of faBolus's clock changes take ids from here up. A pump's history sequence number
    /// counts records from the pump's first, so it never reaches this high, and the two never meet.
    static let clockChangeEventBase: UInt32 = 0xF000_0000

    /// The change goes in the logbook, kept with the pump's own records.
    private func logClockChange(_ change: PumpClockChange) async {
        record.clockChanges &+= 1
        saveRecord()
        let event = HistoryEvent(
            id: Self.clockChangeEventBase &+ record.clockChanges, date: change.at, category: .clock,
            title: PumpClockChange.logbookTitle, detail: change.movement)
        var batch = PumpHistoryBatch()
        batch.events = [event]
        if let historySink {
            do { try await historySink.record(batch) } catch {
                sessionLog.error(
                    "clock change not saved to the logbook: \(String(describing: error), privacy: .public)")
            }
        }
        addEvents([event])
    }

    /// Syncs history and says whether that sync finished: every record of the pump's log asked for, and every
    /// one it sent saved. A record the pump dated in the future is asked for again by later syncs and never
    /// held, so holding every record can't be the test: the pump's clock would then never be set.
    private func historyAllHeld() async -> Bool {
        let before = clock()
        await syncHistory()
        return (record.lastHistorySync ?? .distantPast) >= before
    }
}
