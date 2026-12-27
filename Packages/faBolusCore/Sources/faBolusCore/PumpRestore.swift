import Foundation

/// A backup's pump settings beside what the pump has now, group by group, and the one next write that would bring a group
/// nearer to the backup. Pure: it sends nothing. The app shows a group, the user confirms it, and each write goes through
/// the save its own settings screen uses, with the comparison made again from a fresh read after every one.
///
/// It never offers a value the settings screens wouldn't, never turns Control-IQ off to get a profile past its rules, and
/// never deletes a profile. What it can't do it says, so nothing is left out in silence.
public struct PumpRestore: Sendable {
    /// The settings confirmed together, in the order they are listed.
    public enum Group: Hashable, Sendable {
        case limits
        case profile(String)
        case activeProfile
        case controlIQ, sleepSchedules, lowInsulin, glucoseAlerts, reminders, sounds, buttonBolus

        public var title: String {
            switch self {
            case .limits: return DeliveryLimitsCopy.title
            case .profile(let name): return "Profile “\(name)”"
            case .activeProfile: return "Active profile"
            case .controlIQ: return "Control-IQ"
            case .sleepSchedules: return "Sleep schedules"
            case .lowInsulin: return "Low insulin and Auto-Off"
            case .glucoseAlerts: return "Pump’s glucose alerts"
            case .reminders: return PumpAlertsCopy.remindersHeader
            case .sounds: return PumpSoundsCopy.title
            case .buttonBolus: return QuickBolusCopy.title
            }
        }

        /// The write its saves are gated as.
        public var gatedWrite: GatedPumpWrite {
            switch self {
            case .limits: return .editDeliveryLimits
            case .profile: return .editProfiles
            case .activeProfile: return .activateProfile
            case .controlIQ: return .editControlIQSettings
            case .sleepSchedules: return .editSleepSchedule
            case .lowInsulin, .glucoseAlerts, .reminders, .sounds: return .editPumpAlerts
            case .buttonBolus: return .editQuickBolus
            }
        }
    }

    /// One write, as the settings screens would ask for it.
    public enum Step: Hashable, Sendable {
        case limits(DeliveryLimitsChange)
        case profile(ProfileWrite)
        case controlIQ(ControlIQSettingsChange)
        case sleepSchedule(slot: Int, ControlIQSleepSchedule)
        case alarms(PumpUserSettings)
        case glucoseAlert(PumpCGMGlucoseAlertKind, PumpCGMGlucoseAlert)
        case rateAlert(PumpCGMRateAlertKind, PumpCGMRateAlert)
        case outOfRangeAlert(PumpCGMOutOfRangeAlert)
        case glucoseReminder(PumpGlucoseReminderKind, enabled: Bool, thresholdMgdl: Int?, minutes: Int)
        case mealReminder(index: Int, enabled: Bool, startMinute: Int, minutes: Int, days: Int)
        case siteReminder(enabled: Bool, days: Int, minuteOfDay: Int)
        case sounds(snoozeMinutes: Int, PumpSounds, PumpCGMSound)
        case buttonBolus(QuickBolusChange)
    }

    /// One setting: what the backup has and what the pump has.
    public struct Row: Hashable, Sendable, Identifiable {
        public let title: String
        /// Nil for one the backup doesn't have, as an extra time segment.
        public let backup: String?
        /// Nil for one the pump doesn't have, or hasn't said (`Status.notRead`).
        public let pump: String?
        public let isSame: Bool
        public var id: String { title }
    }

    public enum Status: Hashable, Sendable {
        case same
        /// It can be restored, once confirmed.
        case differs
        /// It differs, and the pump's own screen is where it is changed.
        case onThePump
        /// It differs, and can't be restored now, for this reason.
        case blocked(String)
        case notInBackup
        /// The pump's setting hasn't been read, so the rows have the backup's values only.
        case notRead
    }

    public struct Item: Hashable, Sendable, Identifiable {
        public let group: Group
        public let status: Status
        public let rows: [Row]
        /// The next write, nil when there is none to make.
        public let next: Step?
        /// The rows `next` brings to the backup's values.
        public let settles: Set<String>
        /// What stays as the pump has it after a restore, and why.
        public let leftOut: String?
        /// What to know before confirming.
        public let cautions: [String]
        public var id: Group { group }

        /// Whether `after`, read once `next` was written, shows it did what was asked and nothing else: the rows it
        /// settles now match, and none that matched has moved.
        public func isSettled(by after: Item) -> Bool {
            let same = Set(after.rows.filter(\.isSame).map(\.id))
            // Deleting a segment takes its row away.
            let there = Set(after.rows.map(\.id))
            let kept = rows.filter(\.isSame).allSatisfy { same.contains($0.id) }
            return kept && settles.allSatisfy { same.contains($0) || !there.contains($0) }
        }
    }

    public let backup: PumpSettingsBackup
    let state: PumpState
    let pump: PumpSettingsBackup
    let capabilities: PumpCapabilities

    public init(backup: PumpSettingsBackup, pump state: PumpState) {
        self.backup = backup
        self.state = state
        pump = PumpSettingsBackup(state)
        capabilities = state.capabilities
    }

    /// The backup beside itself, for its values alone.
    private init(_ other: PumpRestore) {
        backup = other.backup
        state = other.state
        pump = other.backup
        capabilities = other.capabilities
    }

    // MARK: The groups

    public var groups: [Group] {
        [.limits] + (backup.profiles?.value.list ?? []).map { .profile($0.name) }
            + [
                .activeProfile, .controlIQ, .sleepSchedules, .lowInsulin, .glucoseAlerts, .reminders, .sounds,
                .buttonBolus
            ]
    }

    public var items: [Item] { groups.map(item) }

    /// The pump's profiles the backup doesn't have. They stay as they are.
    public var otherProfiles: [String] {
        let kept = Set((backup.profiles?.value.list ?? []).map(\.name))
        return (state.personalProfiles?.value ?? []).map(\.name).filter { !kept.contains($0) }
    }

    public func item(_ group: Group) -> Item {
        var draft = draft(group)
        if draft.inBackup, !draft.read {
            // Nothing to compare, but the values are the user's to see: some pumps say them only on their own screen.
            draft.rows = PumpRestore(self).draft(group).rows.map {
                Row(title: $0.title, backup: $0.backup, pump: nil, isSame: false)
            }
        }
        let writes = group.gatedWrite.hasRequiredCapability(in: capabilities)
        let status: Status
        if !draft.inBackup {
            status = .notInBackup
        } else if !draft.read {
            status = .notRead
        } else if draft.rows.allSatisfy(\.isSame) {
            status = .same
        } else if !writes {
            status = .onThePump
        } else if draft.next != nil {
            status = .differs
        } else {
            status = .blocked(draft.problems.joined(separator: " "))
        }
        let next = status == .differs ? draft.next : nil
        return Item(
            group: group, status: status, rows: draft.rows, next: next, settles: next == nil ? [] : draft.settles,
            leftOut: status == .differs && !draft.problems.isEmpty ? draft.problems.joined(separator: " ") : nil,
            cautions: next == nil ? [] : draft.cautions)
    }

    private func draft(_ group: Group) -> Draft {
        switch group {
        case .limits: return limits()
        case .profile(let name): return profile(name)
        case .activeProfile: return activeProfile()
        case .controlIQ: return controlIQ()
        case .sleepSchedules: return sleepSchedules()
        case .lowInsulin: return lowInsulin()
        case .glucoseAlerts: return glucoseAlerts()
        case .reminders: return reminders()
        case .sounds: return sounds()
        case .buttonBolus: return buttonBolus()
        }
    }

    private struct Draft {
        var rows: [Row] = []
        var next: Step?
        var settles: Set<String> = []
        var problems: [String] = []
        var cautions: [String] = []
        /// The backup has any of it, and the pump's side of what it has was read.
        var inBackup = true
        var read = true

        static let notInBackup = Draft(inBackup: false)
        static let notRead = Draft(read: false)

        init(inBackup: Bool = true, read: Bool = true) {
            self.inBackup = inBackup
            self.read = read
        }

        mutating func row(_ title: String, _ backup: String?, _ pump: String?, same: Bool) {
            rows.append(Row(title: title, backup: backup, pump: pump, isSame: same))
        }

        /// The first write wins: one goes at a time.
        mutating func propose(_ step: Step?, settling rows: Set<String>) {
            guard next == nil, let step else { return }
            next = step
            settles = rows
        }

        mutating func cannot(_ why: String) { if !problems.contains(why) { problems.append(why) } }
    }

    private static func notOffered(_ title: String) -> String {
        "\(title): the backup’s value isn’t one faBolus can set."
    }

    // MARK: Limits

    private func limits() -> Draft {
        guard backup.maxBolusMilliunits != nil || backup.basalLimitMilliunits != nil else { return .notInBackup }
        var draft = Draft()
        var change = DeliveryLimitsChange()
        var settles: Set<String> = []
        if let wanted = backup.maxBolusMilliunits?.value {
            guard let now = pump.maxBolusMilliunits?.value else { return .notRead }
            let title = DeliveryLimitsCopy.maxBolus
            draft.row(title, QuickBolus.unitsText(wanted), QuickBolus.unitsText(now), same: wanted == now)
            if wanted != now {
                if wanted % 1000 == 0, DeliveryLimits.maxBolusUnitsRange.contains(wanted / 1000) {
                    change.maxBolusUnits = wanted / 1000
                    settles.insert(title)
                } else {
                    draft.cannot(Self.notOffered(title))
                }
            }
        }
        if let wanted = backup.basalLimitMilliunits?.value {
            guard let now = pump.basalLimitMilliunits?.value else { return .notRead }
            let title = DeliveryLimitsCopy.basalLimit
            draft.row(title, Self.rate(wanted), Self.rate(now), same: wanted == now)
            if wanted != now {
                switch DeliveryLimits.check(
                    DeliveryLimitsChange(basalLimitMilliunits: wanted), profiles: state.personalProfiles?.value)
                {
                case nil:
                    change.basalLimitMilliunits = wanted
                    settles.insert(title)
                case .basalLimitBelowProfiles(let highest)?:
                    draft.cannot(
                        "A profile on the pump runs \(Self.rate(highest)), so the basal limit can’t be lowered to "
                            + "\(Self.rate(wanted)). Restore the profiles first.")
                case .profilesNotRead?:
                    draft.cannot("The pump’s profiles haven’t been read, which the basal limit needs.")
                default: draft.cannot(Self.notOffered(title))
                }
            }
        }
        if !change.isEmpty { draft.propose(.limits(change), settling: settles) }
        return draft
    }

    // MARK: Profiles

    /// The pump's profiles, nil when they weren't read. A new pump's list can be read and be empty, or have none active
    /// (`active` is empty): whether the pump makes the first one active isn't on record.
    private var pumpProfiles: PumpSettingsBackup.Profiles? {
        guard let all = state.personalProfiles?.value else { return pump.profiles?.value }
        return .init(
            active: all.first(where: \.isActive)?.name ?? "", list: all.map(PumpSettingsBackup.Profile.init),
            onlyActive: false)
    }

    private static func title(_ startMinute: Int) -> String { "From \(clock(startMinute))" }
    private static let duration = ProfilesCopy.insulinDuration
    private static let carbs = ProfilesCopy.carbs

    private func profile(_ name: String) -> Draft {
        guard let wanted = backup.profiles?.value.list.first(where: { $0.name == name }) else { return .notInBackup }
        guard let known = pumpProfiles else { return .notRead }
        let now = known.list.first { $0.name == name }
        // Only the active one is read from a pump with its own screen: another isn't known to be missing.
        if now == nil, known.onlyActive { return .notRead }
        var draft = profileRows(wanted, now)
        guard capabilities.managementActions.contains(.profiles), draft.rows.contains(where: { !$0.isSame }) else {
            return draft
        }
        guard let all = state.personalProfiles?.value else { return .notRead }
        let held = all.first { $0.name == name }
        if let problem = profileProblem(wanted, held: held, count: all.count) {
            draft.cannot(problem)
            return draft
        }
        if held?.isActive == true {
            draft.cautions.append(
                "This is the active profile. Your basal changes as each time segment is written, and until it’s done "
                    + "part of the day still runs the old values.")
        }
        if held == nil, all.isEmpty {
            draft.cautions.append(
                "The pump has no profile, so it may make this one active and start its basal as soon as it’s created. "
                    + "Until every time segment is written, the first one’s values run the rest of the day.")
        }
        // What its own screen would ask before saving each segment that changes.
        for segment in wanted.segments {
            let index = held?.segments.firstIndex { $0.startMinute == segment.startMinute }
            if let index, held.map({ ProfileSegmentValues($0.segments[index]) }) == segment { continue }
            if case .ask(let questions) = PersonalProfiles.check(
                segment, index: index, in: held ?? Self.empty(wanted), carbEntry: wanted.carbEntryEnabled,
                basalLimitMilliunits: nil)
            {
                draft.cautions += questions.map { "\(Self.title(segment.startMinute)): \(Self.caution($0))" }
            }
        }
        if let (write, settles) = nextProfileWrite(wanted, held: held) {
            draft.propose(.profile(write), settling: settles)
        }
        return draft
    }

    /// `wanted` before it has a segment: with no profile at all, a segment is judged as a new profile's first, which only one
    /// at midnight can be. That the first is at midnight is checked as the file is opened (`isWellFormed`).
    private static func empty(_ wanted: PumpSettingsBackup.Profile) -> PersonalProfile {
        PersonalProfile(
            profileID: 0, slot: 1, name: wanted.name, insulinDurationMinutes: wanted.insulinDurationMinutes,
            carbEntryEnabled: wanted.carbEntryEnabled, segments: [])
    }

    private static func caution(_ question: PersonalProfiles.SegmentQuestion) -> String {
        switch question {
        case .correctionFactorMissing: return "no correction factor, so no correction bolus."
        case .targetMissing: return "no target, so no correction bolus."
        case .zeroBasal: return "0 U/hr, so no basal insulin."
        }
    }

    private func profileRows(_ wanted: PumpSettingsBackup.Profile, _ now: PumpSettingsBackup.Profile?) -> Draft {
        var draft = Draft()
        func minutes(_ m: Int) -> String { formatDuration(TimeInterval(m * 60)) }
        draft.row(
            Self.duration, minutes(wanted.insulinDurationMinutes), now.map { minutes($0.insulinDurationMinutes) },
            same: wanted.insulinDurationMinutes == now?.insulinDurationMinutes)
        draft.row(
            Self.carbs, Self.onOff(wanted.carbEntryEnabled), now.map { Self.onOff($0.carbEntryEnabled) },
            same: wanted.carbEntryEnabled == now?.carbEntryEnabled)
        let held = now?.segments ?? []
        for start in Set(wanted.segments.map(\.startMinute)).union(held.map(\.startMinute)).sorted() {
            let a = wanted.segments.first { $0.startMinute == start }
            let b = held.first { $0.startMinute == start }
            draft.row(Self.title(start), a.map(Self.text), b.map(Self.text), same: a == b)
        }
        return draft
    }

    /// Why the whole profile can't be restored now. Judged before the first write, so none is left half done for a reason
    /// known at the start.
    private func profileProblem(_ wanted: PumpSettingsBackup.Profile, held: PersonalProfile?, count: Int) -> String? {
        guard let controlIQ = state.controlIQ?.value, let limit = pump.basalLimitMilliunits?.value else {
            return "Control-IQ and the basal limit haven’t been read, which a profile needs."
        }
        guard !wanted.segments.isEmpty else { return "The backup has no time segments for it." }
        if held == nil {
            guard PersonalProfiles.savedName(wanted.name) == wanted.name, !wanted.name.isEmpty else {
                return "Its name has characters faBolus can’t send."
            }
            guard PersonalProfiles.canAddProfile(count: count) else { return ProfilesCopy.full }
        }
        let current = (held?.segments ?? []).map(ProfileSegmentValues.init)
        for segment in wanted.segments {
            let before = current.first { $0.startMinute == segment.startMinute }
            if before == segment { continue }
            let index = held?.segments.firstIndex { $0.startMinute == segment.startMinute }
            if case .refused(let why) = PersonalProfiles.check(
                segment, index: index, in: held ?? Self.empty(wanted), carbEntry: wanted.carbEntryEnabled,
                basalLimitMilliunits: limit)
            {
                if case .basalAboveLimit = why {
                    return ProfilesCopy.refusal(why) + " Restore the limits first."
                }
                return "\(Self.title(segment.startMinute)): \(ProfilesCopy.refusal(why))"
            }
            if controlIQ.isEnabled, before?.targetMgdl != segment.targetMgdl,
                before != nil || segment.targetMgdl != PersonalProfiles.controlIQTargetMgdl
            {
                return Self.fixedByControlIQ
            }
        }
        if controlIQ.isEnabled {
            let duration = held?.insulinDurationMinutes ?? PersonalProfiles.controlIQInsulinDurationMinutes
            guard wanted.insulinDurationMinutes == duration, wanted.carbEntryEnabled == held?.carbEntryEnabled ?? true
            else {
                return Self.fixedByControlIQ
            }
        }
        guard PersonalProfiles.insulinDurationRange.contains(wanted.insulinDurationMinutes) else {
            return Self.notOffered(Self.duration)
        }
        // Segments are added before the extra ones go, so both have to fit at once.
        let starts = Set(wanted.segments.map(\.startMinute)).union(current.map(\.startMinute))
        guard starts.count <= PersonalProfiles.maxSegments else {
            return
                "It has too many different start times to change step by step. Delete some segments of the pump’s first."
        }
        return nil
    }

    static let fixedByControlIQ =
        "While Control-IQ is on, it fixes the target at 110 mg/dL, the insulin duration at 5 hours and carbs on. The "
        + "backup’s differ, so turn Control-IQ off first if you want them."

    /// The next write towards `wanted`. New segments go first, then changes, then the pump's extra segments are deleted: at
    /// every point each minute of the day has either its old values or its new ones, never another segment's.
    private func nextProfileWrite(
        _ wanted: PumpSettingsBackup.Profile, held: PersonalProfile?
    ) -> (ProfileWrite, Set<String>)? {
        guard let held else {
            guard let first = wanted.segments.first else { return nil }
            return (
                .create(
                    name: wanted.name, firstSegment: first, insulinDurationMinutes: wanted.insulinDurationMinutes,
                    carbEntry: wanted.carbEntryEnabled), [Self.duration, Self.carbs, Self.title(first.startMinute)]
            )
        }
        let current = held.segments.map(ProfileSegmentValues.init)
        func settings() -> (ProfileWrite, Set<String>)? {
            guard
                wanted.insulinDurationMinutes != held.insulinDurationMinutes
                    || wanted.carbEntryEnabled != held.carbEntryEnabled
            else { return nil }
            return (
                PersonalProfiles.bolusSettingsWrite(
                    insulinDurationMinutes: wanted.insulinDurationMinutes, carbEntry: wanted.carbEntryEnabled,
                    profile: held), [Self.duration, Self.carbs]
            )
        }
        // Turned off before any segment without a carb ratio is written, and on only once each has one.
        if held.carbEntryEnabled, !wanted.carbEntryEnabled, let write = settings() { return write }
        for segment in wanted.segments where !current.contains(where: { $0.startMinute == segment.startMinute }) {
            return PersonalProfiles.segmentWrite(segment, index: nil, in: held, draft: nil).map {
                ($0, [Self.title(segment.startMinute)])
            }
        }
        for segment in wanted.segments {
            guard let index = current.firstIndex(where: { $0.startMinute == segment.startMinute }),
                current[index] != segment
            else { continue }
            return PersonalProfiles.segmentWrite(segment, index: index, in: held, draft: nil).map {
                ($0, [Self.title(segment.startMinute)])
            }
        }
        for (index, segment) in current.enumerated()
        where !wanted.segments.contains(where: { $0.startMinute == segment.startMinute }) {
            return PersonalProfiles.segmentDeletion(index: index, in: held).map {
                ($0, [Self.title(segment.startMinute)])
            }
        }
        return settings()
    }

    private func activeProfile() -> Draft {
        guard let name = backup.profiles?.value.active else { return .notInBackup }
        guard let known = pumpProfiles else { return .notRead }
        let now = known.active.isEmpty ? nil : known.active
        var draft = Draft()
        let title = Group.activeProfile.title
        draft.row(title, name, now, same: name == now)
        guard name != now, let all = state.personalProfiles?.value else { return draft }
        guard let profile = all.first(where: { $0.name == name }), item(.profile(name)).status == .same else {
            draft.cannot("Restore the profile “\(name)” first.")
            return draft
        }
        guard let controlIQ = state.controlIQ?.value else {
            draft.cannot("Control-IQ hasn’t been read.")
            return draft
        }
        guard PersonalProfiles.canActivate(profile, controlIQOn: controlIQ.isEnabled) else {
            draft.cannot("Control-IQ is on and this profile isn’t complete, so it can’t be made active.")
            return draft
        }
        draft.cautions.append("The pump’s basal changes to this profile’s at once.")
        draft.propose(.profile(.activate(profileID: profile.profileID, slot: profile.slot)), settling: [title])
        return draft
    }

    // MARK: Control-IQ

    private func controlIQ() -> Draft {
        guard let wanted = backup.controlIQ?.value else { return .notInBackup }
        guard let now = pump.controlIQ?.value else { return .notRead }
        var draft = Draft()
        let on = ControlIQSettingsCopy.toggle
        let weight = ControlIQSettingsCopy.weight
        let total = ControlIQSettingsCopy.totalDailyInsulin
        func pounds(_ s: ControlIQSettings) -> String {
            s.weightPounds.map { "\($0) lb" } ?? ControlIQSettingsCopy.notSet
        }
        func units(_ s: ControlIQSettings) -> String {
            s.totalDailyInsulinUnits.map { "\($0) U" } ?? ControlIQSettingsCopy.notSet
        }
        draft.row(on, Self.onOff(wanted.enabled), Self.onOff(now.enabled), same: wanted.enabled == now.enabled)
        draft.row(weight, pounds(wanted), pounds(now), same: wanted.weightPounds == now.weightPounds)
        draft.row(total, units(wanted), units(now), same: wanted.totalDailyInsulinUnits == now.totalDailyInsulinUnits)
        guard wanted.enabled else {
            if now.enabled {
                draft.cautions.append(
                    ControlIQSettingsCopy.turnOffMessage.replacingOccurrences(of: "When you save, ", with: ""))
                draft.propose(.controlIQ(ControlIQSettingsChange(turningOff: now)), settling: [on])
            }
            if draft.rows.dropFirst().contains(where: { !$0.isSame }) {
                draft.cannot(
                    "Weight and total daily insulin can be set only while Control-IQ is on, and the backup has it off.")
            }
            return draft
        }
        let change = ControlIQSettingsChange(
            enabled: true, weightPounds: wanted.weightPounds ?? 0,
            totalDailyInsulinUnits: wanted.totalDailyInsulinUnits ?? 0, pump: now)
        switch ControlIQ.check(change, profiles: state.personalProfiles?.value) {
        case nil:
            if change.turnsOn { draft.cautions.append("Control-IQ starts adjusting your insulin at once.") }
            draft.propose(.controlIQ(change), settling: [on, weight, total])
        case .unchanged?: break
        case .some(let why): draft.cannot(ControlIQSettingsCopy.refusal(why) ?? ControlIQSettingsCopy.notSent)
        }
        return draft
    }

    // MARK: Sleep schedules

    private func sleepSchedules() -> Draft {
        guard let wanted = backup.sleepSchedules?.value else { return .notInBackup }
        guard let now = pump.sleepSchedules?.value else { return .notRead }
        var draft = Draft()
        for slot in 0..<max(wanted.count, now.count) {
            let a = wanted.indices.contains(slot) ? wanted[slot] : nil
            let b = now.indices.contains(slot) ? now[slot] : nil
            let same =
                a.flatMap { a in b.map { SleepSchedules.same($0, a) } } ?? (a?.enabled != true && b?.enabled != true)
            draft.row(
                SleepScheduleCopy.slot(slot), a.map { SleepScheduleCopy.summary($0) },
                b.map { SleepScheduleCopy.summary($0) }, same: same)
        }
        let different = draft.rows.indices.filter { !draft.rows[$0].isSame }
        if different.contains(where: { !SleepSchedules.slots.contains($0) }) {
            draft.cannot("faBolus sets only the pump’s first two sleep schedules.")
        }
        let slots = different.filter(SleepSchedules.slots.contains)
        guard !slots.isEmpty else { return draft }
        guard wanted.count > 1, now.count > 1, let controlIQ = state.controlIQ?.value else {
            draft.cannot(SleepScheduleCopy.closed(.notRead))
            return draft
        }
        guard controlIQ.isEnabled else {
            draft.cannot(SleepScheduleCopy.closed(.controlIQOff))
            return draft
        }
        for slot in slots {
            // Off keeps the times the pump has: only the switch matters then.
            var edit = wanted[slot]
            if !edit.enabled {
                edit = now[slot]
                edit.enabled = false
            }
            if let problem = SleepSchedules.problem(edit, other: now[1 - slot]) {
                // Against the other as it is now; the other may go first and make room.
                if problem != .overlap || slots.count == 1 { draft.cannot(SleepScheduleCopy.problem(problem)) }
                continue
            }
            draft.propose(.sleepSchedule(slot: slot, edit), settling: [SleepScheduleCopy.slot(slot)])
        }
        if draft.next == nil, draft.problems.isEmpty { draft.cannot(SleepScheduleCopy.problem(.overlap)) }
        return draft
    }

    // MARK: Alerts, reminders and sounds

    private func lowInsulin() -> Draft {
        guard let wanted = backup.alarms?.value else { return .notInBackup }
        guard let now = pump.alarms?.value else { return .notRead }
        var draft = Draft()
        let low = PumpAlertsCopy.lowInsulin
        let auto = PumpAlertsCopy.autoOff
        func autoOff(_ s: PumpUserSettings) -> String {
            s.autoOffEnabled ? "After \(s.autoOffHours) h" : Self.onOff(false)
        }
        let sameAuto =
            wanted.autoOffEnabled == now.autoOffEnabled
            && (!wanted.autoOffEnabled || wanted.autoOffHours == now.autoOffHours)
        let sameLow = wanted.lowInsulinThresholdUnits == now.lowInsulinThresholdUnits
        draft.row(low, "\(wanted.lowInsulinThresholdUnits) U", "\(now.lowInsulinThresholdUnits) U", same: sameLow)
        draft.row(auto, autoOff(wanted), autoOff(now), same: sameAuto)
        guard !sameLow || !sameAuto else { return draft }
        // The two are saved together, so both must be values faBolus sends.
        let hours = PumpAlertRules.autoOffHoursRange
        var send = wanted
        if !wanted.autoOffEnabled, !hours.contains(wanted.autoOffHours) {
            // Off, with a time never set: the one the pump has, or the one the settings screen starts at.
            send.autoOffHours = hours.contains(now.autoOffHours) ? now.autoOffHours : 12
        }
        guard
            PumpAlarmsChange(
                lowInsulinUnits: send.lowInsulinThresholdUnits, autoOffEnabled: send.autoOffEnabled,
                autoOffHours: send.autoOffHours) != nil
        else {
            draft.cannot(Self.notOffered(Group.lowInsulin.title))
            return draft
        }
        if wanted.autoOffEnabled != now.autoOffEnabled || wanted.autoOffEnabled && !sameAuto {
            draft.cautions.append(
                PumpAlertsCopy.autoOffDetail(turningOn: send.autoOffEnabled, hours: send.autoOffHours))
        }
        draft.propose(.alarms(send), settling: [low, auto])
        return draft
    }

    private func glucoseAlerts() -> Draft {
        guard backup.glucoseAlerts != nil || backup.rateAlerts != nil || backup.outOfRangeAlert != nil else {
            return .notInBackup
        }
        var draft = Draft()
        if let wanted = backup.glucoseAlerts?.value {
            guard let now = pump.glucoseAlerts?.value else { return .notRead }
            for kind in PumpCGMGlucoseAlertKind.allCases {
                let title = PumpCGMAlertsCopy.glucoseTitle(kind)
                let (a, b) = (wanted.alert(kind), now.alert(kind))
                func text(_ alert: PumpCGMGlucoseAlert) -> String {
                    PumpCGMAlertsCopy.glucoseSummary(
                        enabled: alert.enabled, threshold: Self.mgdl(alert.thresholdMgdl),
                        repeatMinutes: alert.repeatMinutes)
                }
                let same = a == b || !a.enabled && !b.enabled
                draft.row(title, text(a), text(b), same: same)
                if same { continue }
                // Turned off, it keeps the pump's level: that one may always go back.
                let send =
                    a.enabled
                    ? a
                    : PumpCGMGlucoseAlert(
                        enabled: false, thresholdMgdl: b.thresholdMgdl, repeatMinutes: b.repeatMinutes)
                let change = PumpCGMGlucoseAlertChange(
                    kind: kind, enabled: send.enabled, thresholdMgdl: send.thresholdMgdl,
                    repeatMinutes: send.repeatMinutes, current: now)
                if change == nil {
                    draft.cannot(Self.notOffered(title))
                } else {
                    draft.propose(.glucoseAlert(kind, send), settling: [title])
                }
            }
        }
        if let wanted = backup.rateAlerts?.value {
            guard let now = pump.rateAlerts?.value else { return .notRead }
            for kind in PumpCGMRateAlertKind.allCases {
                let title = PumpCGMAlertsCopy.rateTitle(kind)
                let (a, b) = (wanted.alert(kind), now.alert(kind))
                func text(_ alert: PumpCGMRateAlert) -> String {
                    PumpCGMAlertsCopy.rateSummary(
                        enabled: alert.enabled, mgdlPerMinute: alert.mgdlPerMinute, unit: .mgdl)
                }
                let same = a == b || !a.enabled && !b.enabled
                draft.row(title, text(a), text(b), same: same)
                if same { continue }
                let send = a.enabled ? a : PumpCGMRateAlert(enabled: false, mgdlPerMinute: b.mgdlPerMinute)
                let change = PumpCGMRateAlertChange(
                    kind: kind, enabled: send.enabled, mgdlPerMinute: send.mgdlPerMinute, current: now)
                if change == nil {
                    draft.cannot(Self.notOffered(title))
                } else {
                    draft.propose(.rateAlert(kind, send), settling: [title])
                }
            }
        }
        if let wanted = backup.outOfRangeAlert?.value {
            guard let now = pump.outOfRangeAlert?.value else { return .notRead }
            let title = PumpCGMAlertsCopy.outOfRangeTitle
            func text(_ alert: PumpCGMOutOfRangeAlert) -> String {
                alert.enabled ? "After \(formatDuration(TimeInterval(alert.minutes * 60)))" : Self.onOff(false)
            }
            let same = wanted == now || !wanted.enabled && !now.enabled
            draft.row(title, text(wanted), text(now), same: same)
            if !same {
                let send = wanted.enabled ? wanted : PumpCGMOutOfRangeAlert(enabled: false, minutes: now.minutes)
                if let change = PumpCGMOutOfRangeChange(enabled: send.enabled, minutes: send.minutes, current: now) {
                    if change.turnsOff {
                        draft.cautions.append(
                            "\(title) goes off: nothing then tells you when the sensor’s readings stop reaching the pump."
                        )
                    }
                    draft.propose(.outOfRangeAlert(send), settling: [title])
                } else {
                    draft.cannot(Self.notOffered(title))
                }
            }
        }
        for row in draft.rows
        where !row.isSame && row.backup == PumpCGMAlertsCopy.off && row.title != PumpCGMAlertsCopy.outOfRangeTitle {
            draft.cautions.append("\(row.title) goes off, on the pump and on this phone.")
        }
        return draft
    }

    private func reminders() -> Draft {
        guard let wanted = backup.reminders?.value else { return .notInBackup }
        guard let now = pump.reminders?.value else { return .notRead }
        var draft = Draft()
        for kind in [PumpGlucoseReminderKind.low, .high, .afterBolus] {
            let title = PumpAlertsCopy.glucoseTitle(kind)
            let (a, b) = (wanted.glucose(kind), now.glucose(kind))
            let (x, y) = (wanted.thresholdMgdl(kind), now.thresholdMgdl(kind))
            func text(_ r: PumpReminders.Reminder, _ level: Int?) -> String {
                PumpAlertsCopy.glucoseSummary(enabled: r.enabled, minutes: r.frequency, threshold: level.map(Self.mgdl))
            }
            let same = !a.enabled && !b.enabled || a.enabled == b.enabled && x == y && a.frequency == b.frequency
            draft.row(title, text(a, x), text(b, y), same: same)
            if same { continue }
            // Turned off, it keeps the pump's own values where faBolus can send them back, else takes the backup's.
            let choices = a.enabled ? [(x, a.frequency)] : [(y, b.frequency), (x, a.frequency)]
            let send = choices.first {
                PumpGlucoseReminderChange(
                    kind: kind, enabled: a.enabled, thresholdMgdl: $0.0, minutes: $0.1, current: now) != nil
            }
            guard let send else {
                draft.cannot(Self.notOffered(title))
                continue
            }
            draft.propose(
                .glucoseReminder(kind, enabled: a.enabled, thresholdMgdl: send.0, minutes: send.1), settling: [title])
        }
        mealReminders(wanted, now, &draft)
        siteReminder(wanted, now, &draft)
        return draft
    }

    private func mealReminders(_ wanted: PumpReminders, _ now: PumpReminders, _ draft: inout Draft) {
        for index in 0..<PumpAlertRules.mealReminderCount {
            guard wanted.mealBolus.indices.contains(index), now.mealBolus.indices.contains(index) else { continue }
            let title = "Meal bolus \(PumpAlertsCopy.mealSlot(index).lowercased())"
            let (a, b) = (wanted.mealBolus[index], now.mealBolus[index])
            func text(_ r: PumpReminders.Reminder) -> String {
                guard r.enabled else { return PumpAlertsCopy.off }
                guard let window = r.mealWindow else { return PumpAlertsCopy.mealOnTimeNotRead }
                return PumpAlertsCopy.mealSummary(
                    enabled: true, start: Self.clock(window.startMinute),
                    end: Self.clock((window.startMinute + window.minutes) % 1440), days: r.days)
            }
            let same =
                !a.enabled && !b.enabled
                || a.enabled == b.enabled && a.days == b.days && a.startMinute == b.startMinute
                    && a.endMinute == b.endMinute
            draft.row(title, text(a), text(b), same: same)
            if same { continue }
            let choices = (a.enabled ? [a] : [b, a]).compactMap { r in r.mealWindow.map { ($0, r.days) } }
            let send = choices.first {
                PumpMealReminderChange(
                    index: index, enabled: a.enabled, startMinute: $0.0.startMinute, minutes: $0.0.minutes, days: $0.1,
                    current: now) != nil
            }
            guard let (window, days) = send else {
                draft.cannot(Self.notOffered(title))
                continue
            }
            draft.propose(
                .mealReminder(
                    index: index, enabled: a.enabled, startMinute: window.startMinute, minutes: window.minutes,
                    days: days),
                settling: [title])
        }
    }

    private func siteReminder(_ wanted: PumpReminders, _ now: PumpReminders, _ draft: inout Draft) {
        let title = PumpAlertsCopy.siteTitle
        let (a, b) = (wanted.siteChange, now.siteChange)
        func text(_ r: PumpReminders, _ site: PumpReminders.Reminder) -> String {
            PumpAlertsCopy.siteSummary(enabled: site.enabled, days: r.siteChangeDays, time: Self.clock(site.frequency))
        }
        let same =
            !a.enabled && !b.enabled
            || a.enabled == b.enabled && a.frequency == b.frequency && wanted.siteChangeDays == now.siteChangeDays
        draft.row(title, text(wanted, a), text(now, b), same: same)
        if same { return }
        let own = (wanted.siteChangeDays, a.frequency)
        let choices = a.enabled ? [own] : [(now.siteChangeDays, b.frequency), own]
        let send = choices.first { PumpSiteReminderChange(enabled: a.enabled, days: $0.0, minuteOfDay: $0.1) != nil }
        guard let send else { return draft.cannot(Self.notOffered(title)) }
        if a.enabled { draft.cautions.append("The site change reminder counts its days from when it’s restored.") }
        draft.propose(.siteReminder(enabled: a.enabled, days: send.0, minuteOfDay: send.1), settling: [title])
    }

    private func sounds() -> Draft {
        guard backup.sounds != nil || backup.cgmSound != nil || backup.snooze != nil else { return .notInBackup }
        // They are saved together, so each side of all three is needed.
        guard let sounds = pump.sounds?.value, let cgm = pump.cgmSound?.value, let snooze = pump.snooze?.value else {
            return .notRead
        }
        var draft = Draft()
        var (nextSounds, nextCGM, nextSnooze) = (sounds, cgm, snooze.shownMinutes)
        var settles: Set<String> = []
        if let wanted = backup.sounds?.value {
            for category in PumpSoundCategory.allCases {
                let title = PumpSoundsCopy.categoryTitle(category)
                let (a, b) = (wanted[category], sounds[category])
                draft.row(title, PumpSoundsCopy.soundText(a), PumpSoundsCopy.soundText(b), same: a == b)
                if a == b { continue }
                if PumpSoundRules.soundChoices.contains(a) {
                    nextSounds[category] = a
                    settles.insert(title)
                } else {
                    draft.cannot(Self.notOffered(title))
                }
            }
        }
        if let wanted = backup.cgmSound?.value {
            let title = PumpSoundsCopy.cgmTitle
            draft.row(title, PumpSoundsCopy.cgmText(wanted), PumpSoundsCopy.cgmText(cgm), same: wanted == cgm)
            if wanted != cgm {
                nextCGM = wanted
                settles.insert(title)
            }
        }
        if let wanted = backup.snooze?.value.shownMinutes {
            let title = PumpSoundsCopy.snoozeTitle
            draft.row(
                title, PumpSoundsCopy.snoozeText(wanted), PumpSoundsCopy.snoozeText(snooze.shownMinutes),
                same: wanted == snooze.shownMinutes)
            if wanted != snooze.shownMinutes {
                if PumpSoundRules.snoozeChoices.contains(wanted) {
                    nextSnooze = wanted
                    settles.insert(title)
                } else {
                    draft.cannot(Self.notOffered(title))
                }
            }
        }
        if !settles.isEmpty {
            draft.propose(.sounds(snoozeMinutes: nextSnooze, nextSounds, nextCGM), settling: settles)
        }
        return draft
    }

    private func buttonBolus() -> Draft {
        guard let wanted = backup.quickBolus?.value else { return .notInBackup }
        guard let now = pump.quickBolus?.value else { return .notRead }
        var draft = Draft()
        let on = QuickBolusCopy.toggle
        let type = QuickBolusCopy.stepType
        let units = "Insulin step"
        let grams = "Carb step"
        draft.row(on, Self.onOff(wanted.enabled), Self.onOff(now.enabled), same: wanted.enabled == now.enabled)
        draft.row(
            type, QuickBolusCopy.typeName(wanted.increment), QuickBolusCopy.typeName(now.increment),
            same: wanted.increment == now.increment)
        draft.row(
            units, QuickBolus.unitsText(wanted.unitsIncrementMilliunits),
            QuickBolus.unitsText(now.unitsIncrementMilliunits),
            same: wanted.unitsIncrementMilliunits == now.unitsIncrementMilliunits)
        draft.row(
            grams, QuickBolus.gramsText(wanted.carbsIncrementMilligrams),
            QuickBolus.gramsText(now.carbsIncrementMilligrams),
            same: wanted.carbsIncrementMilligrams == now.carbsIncrementMilligrams)
        // The pump button's bolus is sized by these, so all of it is restored or none.
        guard QuickBolus.unitsChoicesMilliunits.contains(wanted.unitsIncrementMilliunits),
            QuickBolus.carbsChoicesMilligrams.contains(wanted.carbsIncrementMilligrams)
        else {
            draft.cannot(Self.notOffered(QuickBolusCopy.step))
            return draft
        }
        let change = QuickBolusChange(
            enabled: wanted.enabled, increment: wanted.increment,
            unitsIncrementMilliunits: wanted.unitsIncrementMilliunits,
            carbsIncrementMilligrams: wanted.carbsIncrementMilligrams, pump: now)
        guard !change.isEmpty else { return draft }
        if wanted.enabled { draft.cautions.append("The pump’s button can then give a bolus without the phone.") }
        draft.propose(.buttonBolus(change), settling: [on, type, units, grams])
        return draft
    }

    // MARK: Words

    private static func onOff(_ on: Bool) -> String { on ? "On" : "Off" }
    private static func mgdl(_ value: Int) -> String { "\(value) mg/dL" }
    private static func rate(_ milliunits: Int) -> String {
        "\(PersonalProfiles.basalText(milliunits)) \(DeliveryLimitsCopy.unitsPerHour)"
    }
    /// The pump's own time of day, the same on every phone.
    static func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60 % 24, minute % 60) }

    static func text(_ s: ProfileSegmentValues) -> String {
        let unset = ProfilesCopy.notSet.lowercased()
        return [
            "Basal \(s.basalMilliunits.map(rate) ?? unset)",
            "Carb ratio \(s.carbRatioMilli.map { "\(PersonalProfiles.carbRatioText($0)) g" } ?? unset)",
            "Correction \(s.correctionFactor.map(mgdl) ?? unset)", "Target \(s.targetMgdl.map(mgdl) ?? unset)"
        ].joined(separator: "\n")
    }
}
