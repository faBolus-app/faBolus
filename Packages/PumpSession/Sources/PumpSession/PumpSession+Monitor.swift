import Foundation
import TandemMessages
import faBolusCore

/// The reads that follow from a reply rather than a timer or a notice, on a pump whose read plan asks for
/// them: a temp rate's percent after the basal flags show one, a malfunction's code after a real malfunction,
/// and the bolus status again after a bolus should have ended.
extension PumpSession {
    /// A bolus seen requesting or delivering for the first time is read again once it should be over, plus the
    /// plan's margin: a pump that never replays a notice raised while the link was down would otherwise leave a
    /// finished bolus shown as running until the next timed read. Timed from when it was first seen: a bolus
    /// first seen while delivering is read late, never early.
    func planBolusEndReread(_ status: CurrentBolusStatusResponse, firstSeen: Bool) {
        let plan = readPlan
        guard let margin = plan.bolusRereadAfterExpectedEnd, let timing = plan.bolusTiming else { return }
        guard status.isActive, status.bolusId > 0 else { return }
        guard firstSeen || bolusEndReread?.bolusId != status.bolusId else { return }
        let units = Double(status.requestedVolume) / 1000
        let pending = status.statusId == 2 ? timing.pendingSeconds : 0
        let expected = pending + timing.deliverySeconds(units: units)
        bolusEndReread = (status.bolusId, uptime().addingTimeInterval(expected + margin))
    }

    func bolusEndRereadTick(now: Uptime) {
        guard let reread = bolusEndReread, now >= reread.at else { return }
        bolusEndReread = nil
        // While the phone follows its own bolus, that delivery's polls read the status every second.
        var reads: [any TandemMessages.Message] = tracked == nil ? [CurrentBolusStatusRequest()] : []
        if readPlan.readsLastBolusWithStatus { reads.append(LastBolusStatusV3Request()) }
        for read in reads where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) }) {
            enqueue([read], priority: isSuspected(read) ? .probe : .status)
        }
    }

    /// The basal status's flags show a temp rate: its percent and end are read (TempRateStatus), as Tandem's
    /// Mobi app reads them keyed on that flag. Not while one is waiting or resting after going unanswered. A
    /// basal notice reads the basal status, so this is also how its temp rate is read.
    func readAfterBasalFlags(_ message: any TandemMessages.Message, plan: PumpReadPlan) {
        guard plan.basal == .basalStatusFlags, let m = message as? CurrentBasalStatusResponse,
            m.cargo.count >= CurrentBasalStatusResponse.props.size, PumpBasalFlags(m.basalModifiedBitmask).tempRate
        else { return }
        let read = TempRateStatusRequest()
        guard !isQueued(TempRateStatusRequest.self), !restingAfterNoAnswer(read, now: uptime()) else { return }
        enqueue([read], priority: isSuspected(read) ? .probe : .status)
    }

    /// PumpStatus says something else is delivering than the last reply did (basal, a bolus, therapy at all, the
    /// cartridge): the states faBolus shows from their own reads are read again, the basal status, the bolus
    /// status and the cartridge's load state. The first reply of a connection, from the status reads on
    /// connecting, reads nothing more: the connection's own reads cover it.
    func readAfterPumpStatus(_ message: any TandemMessages.Message) {
        guard let m = message as? PumpStatusResponse, m.cargo.count >= PumpStatusResponse.props.size else { return }
        let watched: UInt32 = 0b1100_0000_0110_0001  // bits 0, 5, 6, 14, 15
        let before = lastPumpStatus
        lastPumpStatus = m.bitmask
        guard let before, before & watched != m.bitmask & watched else { return }
        var reads: [any TandemMessages.Message] = [CurrentBasalStatusRequest(), LoadStatusRequest()]
        if tracked == nil { reads.append(CurrentBolusStatusRequest()) }
        for read in reads
        where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) })
            && !restingAfterNoAnswer(read, now: uptime())
        {
            enqueue([read], priority: isSuspected(read) ? .probe : .status)
        }
    }

    /// A notification went from its list on a pump that reports twins: the malfunctions are read again at once,
    /// so its twin, still in the list read before, can't stand as a malfunction of the pump's own.
    func readMalfunctionsAfterAClear() {
        let read = MalfunctionStatusRequest()
        guard alertLists.needsMalfunctionRead, !isQueued(MalfunctionStatusRequest.self),
            !restingAfterNoAnswer(read, now: uptime())
        else { return }
        enqueue([read], priority: isSuspected(read) ? .probe : .alerts)
    }

    /// A malfunction that isn't another notification's twin is showing: its code (the highest alarm, alert or
    /// malfunction, HighestAAM) is read, the code Tandem's support asks for.
    func readMalfunctionCode(after message: any TandemMessages.Message, plan: PumpReadPlan) {
        guard plan.readsMalfunctionCode, message is MalfunctionBitmaskStatusResponse,
            alertLists.merged.contains(where: \.isMalfunction)
        else { return }
        let read = HighestAamRequest()
        guard !isQueued(HighestAamRequest.self), !restingAfterNoAnswer(read, now: uptime()) else { return }
        enqueue([read], priority: isSuspected(read) ? .probe : .alerts)
    }
}

/// CurrentBasalStatus's basal-modified bits, as Tandem's Mobi app reads them: bit 0 suspended by the user,
/// bit 1 a temp rate, bit 2 the algorithm changing the rate.
struct PumpBasalFlags: Equatable {
    let suspended: Bool
    let tempRate: Bool
    let algorithm: Bool

    init(_ bits: Int) {
        suspended = bits & 1 != 0
        tempRate = bits & 2 != 0
        algorithm = bits & 4 != 0
    }
}
