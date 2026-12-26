import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// Reading every personal profile slot for the profiles screens: ProfileStatus, then IDPSettings and every
/// IDPSegment of each profile. Only while the screens are open (`watchProfiles`) or after a write from them, for
/// the pump's battery; the active-profile read the calculator side keeps (`ProfileReading`) goes on as it did.
struct ProfileSlotsReading: Sendable {
    /// The profiles screens are open: a profile notice reads the slots again.
    var watched = false
    var reading = false
    /// Something asked while a read was under way: it reads once more when this one ends.
    var again = false
    /// Callers waiting for the read under way and the one after it.
    var waiters: [CheckedContinuation<Bool, Never>] = []
    /// A whole read came in on this connection since the last profile write and the last profile notice: the
    /// only list a write is checked against.
    var current = false
    /// Moves on with each profile write, profile notice and connection: a read that began before one of them
    /// isn't current when it ends.
    var generation = 0
    /// A new connection: the slots are read again once it has held, if the screens are open.
    var readOnConnect = false
    /// Its place among the pump's other reads: the most urgent any of those waiting for it asked for.
    var priority = PumpSession.Priority.user

    mutating func invalidate() {
        generation += 1
        current = false
    }
}

extension PumpSession {
    private var managesProfiles: Bool {
        connectionCapabilities?.managementActions.contains(.profiles) == true && state.link.isConnected
    }

    /// The profiles screens opened (true) or closed. While they are open the slots are read now, and again after
    /// each profile notice; closed, nothing more is read for them.
    public func watchProfiles(_ watched: Bool) async {
        profileSlots.watched = watched
        if watched { await readProfiles() }
    }

    /// A profile notice came: the list read before it is no longer one to write against. A read under way reads
    /// once more when it ends, and with the screens open the slots are read again.
    func profileNoticeForSlots() {
        profileSlots.invalidate()
        if profileSlots.reading { profileSlots.again = true }
        guard profileSlots.watched, managesProfiles else { return }
        Task { await self.readProfiles() }
    }

    /// A new connection: notices raised while away are lost, so the list read before it isn't one to write
    /// against, and the open screens read it again once the connection holds (`profileSlotsTick`).
    func profileSlotsConnected() {
        profileSlots.invalidate()
        profileSlots.readOnConnect = true
    }

    func profileSlotsTick() {
        guard profileSlots.readOnConnect, profileSlots.watched, !profileSlots.reading, managesProfiles,
            onceThisConnection.contains(.settings), !bolusUnderway, preparingDose == 0
        else { return }
        profileSlots.readOnConnect = false
        Task { await self.readProfiles() }
    }

    /// Reads every profile slot and publishes them (`PumpState.personalProfiles`), on a pump whose profiles are
    /// edited from the phone. Not while a bolus goes or is being prepared: a chain of up to a hundred reads would
    /// sit between a cancel and the wire, or ahead of a dose's input reads. Returns whether a whole read came
    /// back; a read asked for during one waits for the next.
    @discardableResult
    public func readProfiles() async -> Bool { await readProfiles(at: .user) }

    @discardableResult
    func readProfiles(at priority: Priority) async -> Bool {
        guard managesProfiles, !bolusUnderway, preparingDose == 0 else { return false }
        if profileSlots.reading {
            profileSlots.priority = min(profileSlots.priority, priority)
            profileSlots.again = true
            return await withCheckedContinuation { profileSlots.waiters.append($0) }
        }
        profileSlots.reading = true
        profileSlots.priority = priority
        profileSlots.readOnConnect = false
        var read = false
        repeat {
            profileSlots.again = false
            read = await readProfileSlotsOnce()
        } while profileSlots.again && managesProfiles
        profileSlots.reading = false
        let waiters = profileSlots.waiters
        profileSlots.waiters = []
        for waiter in waiters { waiter.resume(returning: read) }
        return read
    }

    /// One whole read. Any read that doesn't come back as asked ends it, and nothing is published from part of
    /// one: a list missing a profile would read as that profile deleted.
    private func readProfileSlotsOnce() async -> Bool {
        let generation = profileSlots.generation
        guard let status = await readReply(to: ProfileStatusRequest(), as: ProfileStatusResponse.self),
            status.cargo.count >= ProfileStatusResponse.props.size
        else { return false }
        var profiles: [PersonalProfile] = []
        // Slot 0 is the active profile; -1 marks an empty slot.
        for (slot, id) in status.idpSlotIds.prefix(max(0, status.numberOfProfiles)).enumerated() where id >= 0 {
            guard let profile = await readProfile(id: id, slot: slot) else { return false }
            profiles.append(profile)
        }
        let now = clock()
        state.personalProfiles = Observed(profiles, measuredAt: now, receivedAt: now)
        emitReadings([.personalProfiles])
        if profileSlots.generation == generation { profileSlots.current = true }
        return true
    }

    private func readProfile(id: Int, slot: Int) async -> PersonalProfile? {
        guard let settings = await readReply(to: IDPSettingsRequest(idpId: id), as: IDPSettingsResponse.self),
            settings.cargo.count >= IDPSettingsResponse.props.size, settings.idpId == id,
            (0...PersonalProfiles.maxSegments).contains(settings.numberOfProfileSegments)
        else { return nil }
        var segments: [InsulinDeliveryProfile.Segment] = []
        var unmarkedBasal: Int?
        // 0 to count - 1: an index past the last drops the link.
        for index in 0..<settings.numberOfProfileSegments {
            guard
                let segment = await readReply(
                    to: IDPSegmentRequest(idpId: id, segmentIndex: index), as: IDPSegmentResponse.self),
                segment.cargo.count >= IDPSegmentResponse.props.size, segment.idpId == id,
                segment.segmentIndex == index
            else { return nil }
            segments.append(ProfileReading.segment(segment))
            if segments.last?.basalUnitsPerHour == nil, segment.basalRateUnitsPerHour > 0 {
                let rate = Int((segment.basalRateUnitsPerHour * 1000).rounded())
                unmarkedBasal = max(unmarkedBasal ?? 0, rate)
            }
        }
        return PersonalProfile(
            profileID: id, slot: slot, name: settings.name, insulinDurationMinutes: settings.insulinDuration,
            carbEntryEnabled: settings.carbEntry, segments: segments, unmarkedBasalMilliunits: unmarkedBasal)
    }

    /// One read of the chain. A bolus that started, or began being prepared, since the chain began ends it here,
    /// not as a whole read: none of the rest goes during it.
    private func readReply<R: TandemMessages.Message>(
        to request: any TandemMessages.Message, as type: R.Type
    ) async -> R? {
        // Nobody waits for it.
        let inBackground = profileSlots.priority == .settings
        guard !bolusUnderway, preparingDose == 0,
            case .reply(let reply) = await exchange(
                request, priority: inBackground && isSuspected(request) ? .probe : profileSlots.priority,
                deadline: inBackground ? config.backgroundReadDeadline : nil)
        else { return nil }
        return reply.message as? R
    }

    /// Sends one profile write. It counts as done only when the reply's status is 0 and, where the reply has one,
    /// its status type says success (2). Whatever the answer, the slots are read again at once, so the screens
    /// show what the pump has rather than what was asked. After a write the pump took, or may have, the calculator
    /// side's active profile is the one that read found, or none until it is read again
    /// (`activeProfileAfterWrite`).
    ///
    /// It is checked against a whole read of every slot on this connection since the last profile write and
    /// notice, read first if there is none: the profile it names must be in the slot it names, so a screen showing
    /// an older list never deletes or activates the profile now in that slot.
    public func writeProfile(_ write: ProfileWrite) async -> ProfileWriteResult {
        if let hold = profileWriteHold(write) { return ProfileWriteResult(outcome: .notSent, held: hold) }
        profileWriteUnderway = true
        defer { profileWriteEnded() }
        if !profileSlots.current || profileSlots.reading { await readProfiles() }
        // Asked again after the read: a bolus may have started meanwhile.
        if let hold = profileWriteHold(write, claimed: true) {
            return ProfileWriteResult(outcome: .notSent, held: hold)
        }
        guard profileSlots.current, !profileSlots.reading, let profiles = state.personalProfiles?.value,
            Self.names(write, rightIn: profiles)
        else { return ProfileWriteResult(outcome: .notSent, held: .notRead) }
        if let hold = Self.limitHold(write, over: profiles) { return ProfileWriteResult(outcome: .notSent, held: hold) }
        // TandemKit builds a request only from values in its ranges; faBolus checked them first, so a nil here is
        // the two disagreeing, and nothing goes.
        guard let request = built(Self.request(for: write), Self.requestName(write)) else {
            return ProfileWriteResult(outcome: .notSent, held: .outOfRange)
        }
        profileSlots.invalidate()
        var refusal: ProfileWriteRefusal?
        let outcome = await signedWrite(
            request,
            status: { message in
                guard let reply = Self.profileReply(message) else { return nil }
                // A status-0 reply whose status type isn't success counts as a refusal.
                if reply.status == 0, !reply.accepted {
                    refusal = reply.statusType.flatMap(ProfileWriteRefusal.init(rawValue:))
                    return 1
                }
                return reply.status
            },
            stillWanted: { await self.profileWriteMayGo() })
        guard outcome != .notSent else {
            return ProfileWriteResult(outcome: .notSent, held: bolusUnderway || preparingDose > 0 ? .bolus : nil)
        }
        // A read that began after the one above, while the write still waited, may have come back before the write
        // landed: it isn't one to write against either.
        profileSlots.invalidate()
        let readWhole = await readProfiles()
        if outcome != .refused {
            activeProfileAfterWrite(readWhole ? state.personalProfiles?.value.first(where: \.isActive) : nil)
        } else {
            profileReading.askAfterEdit(now: uptime())
        }
        // The pump took it, or may have, and no whole read since says what it has: the list shown is dropped, so
        // the screens say it isn't read and offer nothing until it is.
        if !readWhole, outcome != .refused, state.personalProfiles != nil {
            state.personalProfiles = nil
            emitReadings([.personalProfiles])
        }
        tick()
        var created: PersonalProfile?
        switch write {
        case .create(let name, _, _, _), .duplicate(_, let name):
            let before = Set(profiles.map(\.profileID))
            created = state.personalProfiles?.value.first { !before.contains($0.profileID) && $0.name == name }
        default: break
        }
        return ProfileWriteResult(
            outcome: outcome, refusal: refusal, created: created,
            after: readWhole ? state.personalProfiles?.value : nil)
    }

    /// Why a profile write isn't sent now, if it isn't. Activating a profile, or changing the active one's basal,
    /// changes delivery at once, so, as for a temp rate, nothing goes while a bolus is under way or being
    /// prepared, nor beside another profile write. Nor beside a limits, Control-IQ or quick bolus save: the basal
    /// limit, turning Control-IQ on, or a quick bolus in grams, was checked against the profiles as they were read
    /// before this write.
    ///
    /// - Parameter claimed: this write has already claimed `profileWriteUnderway`.
    func profileWriteHold(_ write: ProfileWrite, claimed: Bool = false) -> ProfileWriteHold? {
        guard managesProfiles else { return .notConnected }
        if bolusUnderway || preparingDose > 0 { return .bolus }
        if (profileWriteUnderway && !claimed) || tempRateWriteUnderway || deliveryLimitsWriteUnderway
            || controlIQSettingsWriteUnderway || quickBolusWriteUnderway
        {
            return .busy
        }
        guard Self.valuesAllowed(write) else { return .outOfRange }
        return nil
    }

    /// The profile a write names is where the read puts it: the ID in the slot named, a copy's source in the
    /// list, a segment deleted at the index and start it names, and one changed still as it was when the change was
    /// made: the change marks only the fields that differ from it, so over another segment they'd be the wrong ones.
    static func names(_ write: ProfileWrite, rightIn profiles: [PersonalProfile]) -> Bool {
        func profile(_ id: Int, _ slot: Int) -> PersonalProfile? {
            profiles.first { $0.slot == slot && $0.profileID == id }
        }
        switch write {
        case .create: return true
        case .duplicate(let source, _): return profiles.contains { $0.profileID == source }
        case .rename(let id, let slot, _), .delete(let id, let slot), .activate(let id, let slot),
            .bolusSettings(let id, let slot, _, _, _):
            return profile(id, slot) != nil
        case .segment(let id, let slot, let index, let operation, let values, _, let original):
            guard let segments = profile(id, slot)?.segments else { return false }
            switch operation {
            case .add: return true
            case .modify:
                return segments.indices.contains(index)
                    && original.map { $0 == ProfileSegmentValues(segments[index]) } != false
            case .delete:
                return segments.indices.contains(index) && segments[index].startMinute == values.startMinute
            }
        }
    }

    private func profileWriteEnded() {
        profileWriteUnderway = false
        profileWriteQueued = false
        let waiters = profileWriteWaiters
        profileWriteWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Returns once no profile write that may reach the pump is out. A dose prepared meanwhile would be composed
    /// from the carb ratio, correction factor and basal of before the write and delivered under the profile after
    /// it. The caller counts as preparing a dose first, so a write whose turn hasn't come
    /// never goes (`profileWriteMayGo`, `withdrawHeldWrites`), and the read after one ends early.
    func profileWriteSettled() async {
        guard profileWriteUnderway, profileWriteQueued else { return }
        await withCheckedContinuation { profileWriteWaiters.append($0) }
    }

    /// Asked when the write's turn comes, just before it goes: a bolus that started or began being prepared meanwhile
    /// withdraws it, as the queue does while it waits, so it never reaches the pump during the bolus, or after it, long
    /// after the press.
    func profileWriteMayGo() -> Bool {
        guard managesProfiles, !bolusUnderway, preparingDose == 0 else { return false }
        profileWriteQueued = true
        return true
    }

    /// The values a write sets are ones the screens take, checked again here so no caller sends past them. A
    /// segment's deletion sends the pump's own values, marked unset, and isn't checked.
    static func valuesAllowed(_ write: ProfileWrite) -> Bool {
        switch write {
        case .create(_, let segment, let duration, _):
            return PersonalProfiles.isSendable(segment) && PersonalProfiles.insulinDurationRange.contains(duration)
        case .segment(_, _, _, let operation, let values, _, _):
            return operation == .delete || PersonalProfiles.isSendable(values)
        case .bolusSettings(_, _, let duration, _, _):
            return PersonalProfiles.insulinDurationRange.contains(duration)
        case .duplicate, .rename, .delete, .activate:
            return true
        }
    }

    /// The screens' own limits, checked again here against the pump's profiles as just read, which the screen's list
    /// may lag, so no caller sends past them: six profiles, no two of one name, never the active one deleted or made
    /// active again, and 16 segments, no two starting together. Nil when the write is within them.
    static func limitHold(_ write: ProfileWrite, over profiles: [PersonalProfile]) -> ProfileWriteHold? {
        func named(_ name: String, except id: Int? = nil) -> Bool {
            profiles.contains { $0.name == name && $0.profileID != id }
        }
        switch write {
        case .create(let name, _, _, _), .duplicate(_, let name):
            guard PersonalProfiles.canAddProfile(count: profiles.count) else { return .limit }
            return named(name) ? .nameTaken : nil
        case .rename(let id, _, let name): return named(name, except: id) ? .nameTaken : nil
        case .delete(_, let slot), .activate(_, let slot): return slot == 0 ? .limit : nil
        case .segment(let id, let slot, let index, let operation, let values, _, _):
            guard operation != .delete, let profile = profiles.first(where: { $0.slot == slot && $0.profileID == id })
            else { return nil }
            if operation == .add, !PersonalProfiles.canAddSegment(to: profile) { return .tooManySegments }
            let others = profile.segments.enumerated().filter { operation == .add || $0.offset != index }
            return others.contains { $0.element.startMinute == values.startMinute } ? .startTimeTaken : nil
        case .bolusSettings: return nil
        }
    }

    /// The TandemKit request's name, for the log when TandemKit won't build it.
    static func requestName(_ write: ProfileWrite) -> StaticString {
        switch write {
        case .create, .duplicate: return "CreateIDPRequest"
        case .rename: return "RenameIDPRequest"
        case .delete: return "DeleteIDPRequest"
        case .activate: return "SetActiveIDPRequest"
        case .segment: return "SetIDPSegmentRequest"
        case .bolusSettings: return "SetIDPSettingsRequest"
        }
    }

    /// The TandemKit request for a write; nil when TandemKit won't build it: a name the pump's field can't hold
    /// whole, a basal over 15 U/hr, or a value past its field.
    static func request(for write: ProfileWrite) -> (any TandemMessages.Message)? {
        switch write {
        case .create(let name, let segment, let duration, let carbs):
            // The first segment's set fields and its start, and both bolus settings, are marked; a new profile
            // is never made active by this.
            return CreateIDPRequest(
                name: name, firstSegmentProfileCarbRatio: segment.carbRatioMilli ?? 0,
                firstSegmentProfileStartTime: segment.startMinute,
                firstSegmentProfileBasalRate: segment.basalMilliunits ?? 0,
                firstSegmentProfileTargetBG: segment.targetMgdl ?? 0,
                firstSegmentProfileISF: segment.correctionFactor ?? 0, profileInsulinDuration: duration,
                timeSegmentBitmask: PersonalProfiles.changedFields(segment, from: nil).rawValue,
                bolusSettingsBitmask: ProfileBolusSettingsFields([.insulinDuration, .carbEntry]).rawValue,
                carbEntry: carbs ? 1 : 0, idpSourceId: 0xFF)
        case .duplicate(let sourceID, let name):
            // The source's ID carries everything; the segment and settings fields are zero and marked unset.
            return CreateIDPRequest(
                name: name, firstSegmentProfileCarbRatio: 0, firstSegmentProfileStartTime: 0,
                firstSegmentProfileBasalRate: 0, firstSegmentProfileTargetBG: 0, firstSegmentProfileISF: 0,
                profileInsulinDuration: 0, timeSegmentBitmask: 0, bolusSettingsBitmask: 0, carbEntry: 0,
                idpSourceId: sourceID)
        case .rename(let id, let slot, let name):
            return RenameIDPRequest(idpId: id, profileIndex: slot, profileName: name)
        case .delete(let id, let slot):
            return DeleteIDPRequest(idpId: id, profileIndex: slot)
        case .activate(let id, let slot):
            return SetActiveIDPRequest(idpId: id, profileIndex: slot)
        case .segment(let id, let slot, let index, let operation, let values, let fields, _):
            return SetIDPSegmentRequest(
                idpId: id, profileIndex: slot, segmentIndex: index, operationId: operation.rawValue,
                profileStartTime: values.startMinute, profileBasalRate: values.basalMilliunits ?? 0,
                profileCarbRatio: values.carbRatioMilli ?? 0, profileTargetBG: values.targetMgdl ?? 0,
                profileISF: values.correctionFactor ?? 0, idpStatusId: fields.rawValue)
        case .bolusSettings(let id, let slot, let duration, let carbs, let fields):
            return SetIDPSettingsRequest(
                idpId: id, profileIndex: slot, profileInsulinDuration: duration, profileCarbEntry: carbs ? 1 : 0,
                changeTypeId: fields.rawValue)
        }
    }

    /// A profile write's reply: its status, whether it says done, and its status type where it has one
    /// (activating's reply is the status alone).
    static func profileReply(
        _ message: any TandemMessages.Message
    ) -> (status: Int, accepted: Bool, statusType: Int?)? {
        switch message {
        case let r as CreateIDPResponse: return (r.status, r.accepted, r.statusType)
        case let r as DeleteIDPResponse: return (r.status, r.accepted, r.statusType)
        case let r as RenameIDPResponse: return (r.status, r.accepted, r.statusType)
        case let r as SetIDPSegmentResponse: return (r.status, r.accepted, r.statusType)
        case let r as SetIDPSettingsResponse: return (r.status, r.accepted, r.statusType)
        case let r as SetActiveIDPResponse: return (r.status, r.accepted, nil)
        default: return nil
        }
    }
}
