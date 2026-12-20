import Foundation
import TandemMessages
import faBolusCore

/// Reading the pump's active insulin delivery profile: ProfileStatus, then IDPSettings for the active
/// profile, then IDPSegment for each of its segments, 0 to count - 1 (pumpX2's request builder asks for 1 to
/// count, and an index past the last drops the link). t:connect and Mobi send the same three reads, with no
/// API check; both re-read every profile on every trigger. faBolus reads the active profile only, keeps it
/// per pump unit, and re-reads it only when something says it changed, for the pump's battery.
struct ProfileReading: Sendable {
    enum Want: Int, Comparable, Sendable {
        case none
        /// ProfileStatus, then the rest only if the active profile isn't the one kept.
        case status
        /// The whole profile, whatever is kept.
        case full

        static func < (lhs: Want, rhs: Want) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct InFlight: Sendable {
        let profileID: Int
        var name = ""
        var insulinDurationMinutes = 0
        var carbEntryEnabled = false
        var segmentCount: Int?
        var segments: [Int: InsulinDeliveryProfile.Segment] = [:]
    }

    var want: Want = .none
    /// Not before this. The latest ask sets it: each notice in a burst of edits on the pump moves the read
    /// past the burst, and a new connection asks at once even while a failed read's retry waits.
    var wantAt: Uptime?
    /// The ProfileStatus queued now asks for the whole profile.
    var statusFull = false
    var inFlight: InFlight?
    /// The last read a calculator snapshot's mismatch asked for, so a pump whose snapshot never matches (a
    /// segment boundary placed a minute off, an unset field) can't keep re-reading the profile.
    var lastMismatchRead: Uptime?

    /// How long after a profile-change notice the read waits for more.
    static let editQuiet: TimeInterval = 45
    /// How long a failed read waits before trying again by itself.
    static let retryAfterFailure: TimeInterval = 30 * 60
    /// The least time between reads a snapshot mismatch asks for.
    static let mismatchInterval: TimeInterval = 30 * 60

    /// While the pump's profile is being edited (a profile notice in the last `editQuiet`), no read goes before
    /// the edits go quiet, whatever else asks: a read mid-edit would only be read again.
    var quietUntil: Uptime?

    mutating func ask(_ wanted: Want, notBefore: Uptime) {
        if wanted > want { want = wanted }
        wantAt = max(notBefore, quietUntil ?? notBefore)
    }

    /// A profile notice: the whole profile, once the edits have gone quiet.
    mutating func askAfterEdit(now: Uptime) {
        quietUntil = now.addingTimeInterval(Self.editQuiet)
        ask(.full, notBefore: now)
    }

    /// The segment a reply describes, its unset fields nil. The status bits are pumpX2's (1 basal, 2 carb
    /// ratio, 4 target, 8 correction factor, 16 start time); whether a t:slim sets them is unverified, and a
    /// field the pump marks unset is never read as zero.
    static func segment(_ m: IDPSegmentResponse) -> InsulinDeliveryProfile.Segment {
        let set = m.idpStatusId
        return InsulinDeliveryProfile.Segment(
            startMinute: m.profileStartTime,
            basalUnitsPerHour: set & 1 != 0 ? m.basalRateUnitsPerHour : nil,
            carbRatio: set & 2 != 0 && m.profileCarbRatio > 0 ? m.carbRatioGramsPerUnit : nil,
            targetMgdl: set & 4 != 0 ? m.profileTargetBG : nil,
            insulinSensitivity: set & 8 != 0 && m.profileISF > 0 ? m.profileISF : nil)
    }
}

/// The active profile as last read from one pump unit.
public struct CachedProfile: Sendable, Equatable, Codable {
    public var profile: InsulinDeliveryProfile
    /// When it was read, by the phone's clock. A profile edit the pump logged after this asks for a new read.
    public var readAt: Date

    public init(profile: InsulinDeliveryProfile, readAt: Date) {
        self.profile = profile
        self.readAt = readAt
    }
}

extension PumpSession {
    /// The pump's wall clock minus the phone's, both counted from the pump's epoch; nil before a clock read.
    var wallClockOffset: TimeInterval? {
        anchor.map { Double($0.pumpTime) - $0.phoneTime.timeIntervalSince(InsulinDeliveryProfile.pumpEpoch) }
    }

    /// Queues the next profile read when one is wanted and may go: after the settings group (so the
    /// connection has held), never while a bolus goes or a dose is being prepared (a read of up to 18 requests
    /// would sit between a cancel and the wire), one chain at a time.
    func profileTick(now: Uptime) {
        guard profileReading.want != .none, profileReading.inFlight == nil, let at = profileReading.wantAt,
            now >= at, onceThisConnection.contains(.settings), !bolusUnderway, preparingDose == 0,
            !isQueued(ProfileStatusRequest.self)
        else { return }
        profileReading.statusFull = profileReading.want == .full
        profileReading.want = .none
        profileReading.wantAt = nil
        profileReading.quietUntil = nil
        let read = ProfileStatusRequest()
        enqueue([read], priority: isSuspected(read) ? .probe : .settings)
    }

    /// Applies any reply the profile read follows. A profile reply someone waits on (the read of every slot) is
    /// that caller's: it neither republishes the kept profile nor starts or feeds this chain.
    func applyProfileReply(_ message: any TandemMessages.Message, waited: Bool = false) {
        switch message {
        case let m as ProfileStatusResponse: if !waited { profileStatus(m) }
        case let m as IDPSettingsResponse: if !waited { profileSettings(m) }
        case let m as IDPSegmentResponse: if !waited { profileSegment(m) }
        case is BolusCalcDataSnapshotResponse: checkProfileAgainstSnapshot()
        case is TimeSinceResetResponse: refreshProfileClock()
        default: break
        }
    }

    /// A profile read that went unanswered or was refused ends there. Nothing is recorded against the
    /// profile: the next connection, notice or mismatch asks again, and so does a timer after a long wait, so
    /// one bad reply never turns the profile off for good.
    func profileRequestFailed(_ message: any TandemMessages.Message) {
        guard message is ProfileStatusRequest || message is IDPSettingsRequest || message is IDPSegmentRequest
        else { return }
        sessionLog.notice("profile read ended without an answer; asking again later")
        profileReadAbandoned()
    }

    /// Ends the chain under way and asks again after a long wait.
    private func profileReadAbandoned() {
        let wasFull = profileReading.statusFull || profileReading.inFlight != nil
        profileReading.inFlight = nil
        profileReading.statusFull = false
        queue.removeAll {
            $0.continuation == nil && ($0.message is IDPSegmentRequest || $0.message is IDPSettingsRequest)
        }
        profileReading.ask(
            wasFull ? .full : .status, notBefore: uptime().addingTimeInterval(ProfileReading.retryAfterFailure))
    }

    /// The user asked to try the profile again (the missed-meal setting's "Try again"): what this app recorded
    /// about the profile reads on this pump is forgotten, as the developer retest does, and the whole profile
    /// is read at the next chance. A pump that refused them once is asked again rather than never.
    public func retryProfileRead() async {
        for key in [
            MessageKey(ProfileStatusRequest.self), MessageKey(IDPSettingsRequest.self),
            MessageKey(IDPSegmentRequest.self)
        ] {
            await retest(key)
        }
        profileReading.ask(.full, notBefore: uptime())
        tick()
    }

    private func profileStatus(_ m: ProfileStatusResponse) {
        let full = profileReading.statusFull
        profileReading.statusFull = false
        // Slot 0 is the active profile; -1 marks an empty slot. A pump with no profile has nothing to read.
        guard m.numberOfProfiles > 0, let active = m.idpSlotIds.first, active >= 0 else {
            if state.profile != nil {
                state.profile = nil
                emitReadings([.profile])
            }
            return
        }
        if !full, let unit = identity?.unit, let cached = record.profiles[unit], cached.profile.profileID == active {
            publishProfile(cached.profile)
            return
        }
        profileReading.inFlight = ProfileReading.InFlight(profileID: active)
        enqueue([IDPSettingsRequest(idpId: active)], priority: .settings)
    }

    private func profileSettings(_ m: IDPSettingsResponse) {
        guard var read = profileReading.inFlight, m.idpId == read.profileID, read.segmentCount == nil else { return }
        // Mobi allows at most 16 segments; a count outside that is a reply this read can't follow.
        guard (1...16).contains(m.numberOfProfileSegments) else {
            sessionLog.error("profile settings reply names \(m.numberOfProfileSegments) segments; not read")
            profileReadAbandoned()
            return
        }
        read.name = m.name
        read.insulinDurationMinutes = m.insulinDuration
        read.carbEntryEnabled = m.carbEntry
        read.segmentCount = m.numberOfProfileSegments
        profileReading.inFlight = read
        enqueue(
            (0..<m.numberOfProfileSegments).map { IDPSegmentRequest(idpId: read.profileID, segmentIndex: $0) },
            priority: .settings)
    }

    private func profileSegment(_ m: IDPSegmentResponse) {
        guard var read = profileReading.inFlight, let count = read.segmentCount, m.idpId == read.profileID,
            (0..<count).contains(m.segmentIndex)
        else { return }
        read.segments[m.segmentIndex] = ProfileReading.segment(m)
        guard read.segments.count == count else {
            profileReading.inFlight = read
            return
        }
        profileReading.inFlight = nil
        let profile = InsulinDeliveryProfile(
            profileID: read.profileID, name: read.name, insulinDurationMinutes: read.insulinDurationMinutes,
            carbEntryEnabled: read.carbEntryEnabled, segments: (0..<count).compactMap { read.segments[$0] },
            wallClockOffset: wallClockOffset ?? 0)
        // A whole profile starts at the pump's midnight; one that doesn't can't place any time on it.
        guard profile.segments.first?.startMinute == 0 else {
            sessionLog.error("profile read has no segment at midnight; not kept")
            profileReadAbandoned()
            return
        }
        if let unit = identity?.unit {
            record.profiles[unit] = CachedProfile(profile: profile, readAt: clock())
            saveRecord()
        }
        publishProfile(profile)
    }

    /// Shows the profile placed on the pump's clock as it reads now. Without a clock read it can't be placed,
    /// so it waits for one rather than guess the pump's day.
    private func publishProfile(_ profile: InsulinDeliveryProfile) {
        guard let offset = wallClockOffset else { return }
        var placed = profile
        placed.wallClockOffset = offset
        let now = clock()
        state.profile = Observed(placed, measuredAt: now, receivedAt: now)
        emitReadings([.profile])
    }

    /// A profile write the pump took, or may have taken: the active profile kept for the calculator side may be
    /// the one from before it, and a missed-meal prefill or a temp rate's plan would use it. It is replaced at once
    /// by the slot read's active profile when that read came in whole after the write, and dropped otherwise, and
    /// then read whole again: at once when dropped, once the edits go quiet when replaced. A chain under way may
    /// mix replies from before the write with ones after, so it ends here.
    func activeProfileAfterWrite(_ slotRead: PersonalProfile?) {
        profileReading.inFlight = nil
        profileReading.statusFull = false
        queue.removeAll {
            $0.continuation == nil && ($0.message is IDPSegmentRequest || $0.message is IDPSettingsRequest)
        }
        let unit = identity?.unit
        if let slotRead, slotRead.isActive, slotRead.segments.first?.startMinute == 0 {
            let profile = InsulinDeliveryProfile(
                profileID: slotRead.profileID, name: slotRead.name,
                insulinDurationMinutes: slotRead.insulinDurationMinutes, carbEntryEnabled: slotRead.carbEntryEnabled,
                segments: slotRead.segments, wallClockOffset: wallClockOffset ?? 0)
            if let unit {
                record.profiles[unit] = CachedProfile(profile: profile, readAt: clock())
                saveRecord()
            }
            if wallClockOffset != nil {
                publishProfile(profile)
            } else if state.profile != nil {
                state.profile = nil
                emitReadings([.profile])
            }
            profileReading.askAfterEdit(now: uptime())
            return
        }
        if let unit, record.profiles[unit] != nil {
            record.profiles[unit] = nil
            saveRecord()
        }
        if state.profile != nil {
            state.profile = nil
            emitReadings([.profile])
        }
        profileReading.quietUntil = nil
        profileReading.ask(.full, notBefore: uptime())
    }

    /// The pump's clock was read again: the profile follows it when the offset moved (someone set the pump's
    /// clock, or the phone's).
    private func refreshProfileClock() {
        guard let profile = state.profile?.value, let offset = wallClockOffset,
            abs(offset - profile.wallClockOffset) >= 30
        else { return }
        publishProfile(profile)
    }

    /// The calculator snapshot names the pump's current carb ratio and correction factor. When they differ
    /// from the kept profile's segment for now, the profile changed without a notice reaching the phone, and
    /// it is read again. Target isn't compared: Control-IQ shows a fixed target.
    private func checkProfileAgainstSnapshot() {
        guard let profile = state.profile?.value, let calculator = state.bolusCalculator?.value,
            let segment = profile.segment(at: clock())
        else { return }
        let carbRatioDiffers =
            calculator.carbRatio > 0 && segment.carbRatio.map { abs($0 - calculator.carbRatio) > 0.001 } == true
        let sensitivityDiffers =
            calculator.correctionFactor > 0
            && segment.insulinSensitivity.map { $0 != calculator.correctionFactor } == true
        guard carbRatioDiffers || sensitivityDiffers else { return }
        let now = uptime()
        if let last = profileReading.lastMismatchRead, now.timeIntervalSince(last) < ProfileReading.mismatchInterval {
            return
        }
        profileReading.lastMismatchRead = now
        profileReading.ask(.full, notBefore: now)
    }

    /// History sync saw the pump log a profile edit after the kept profile was read.
    func profileEditLogged(at date: Date) {
        guard let unit = identity?.unit else { return }
        if let cached = record.profiles[unit], cached.readAt >= date { return }
        profileReading.ask(.full, notBefore: uptime())
    }
}
