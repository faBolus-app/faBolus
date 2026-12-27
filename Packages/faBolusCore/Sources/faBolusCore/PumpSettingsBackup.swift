import Foundation

/// The pump's settings as a backup keeps them: what the pump last reported, each with when it said so, and nothing that
/// names the pump (no serial, no pairing) or says what it is doing. A setting never read is nil, never a guess.
///
/// Every type here decodes strictly, so a value that can't be read fails the whole file rather than reading as a default.
public struct PumpSettingsBackup: Codable, Hashable, Sendable {
    public struct Read<Value: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
        public var value: Value
        public var at: Date

        public init(_ value: Value, at: Date) {
            self.value = value
            self.at = at
        }
    }

    public struct Profile: Codable, Hashable, Sendable {
        public var name: String
        public var insulinDurationMinutes: Int
        public var carbEntryEnabled: Bool
        /// By start time.
        public var segments: [ProfileSegmentValues]

        public init(name: String, insulinDurationMinutes: Int, carbEntryEnabled: Bool, segments: [ProfileSegmentValues])
        {
            self.name = name
            self.insulinDurationMinutes = insulinDurationMinutes
            self.carbEntryEnabled = carbEntryEnabled
            self.segments = segments.sorted { $0.startMinute < $1.startMinute }
        }
    }

    public struct Profiles: Codable, Hashable, Sendable {
        /// The active profile's name.
        public var active: String
        public var list: [Profile]
        /// Only the active one could be read (a pump with its own screen).
        public var onlyActive: Bool

        public init(active: String, list: [Profile], onlyActive: Bool) {
            self.active = active
            self.list = list
            self.onlyActive = onlyActive
        }
    }

    public var model: PumpModel
    public var profiles: Read<Profiles>?
    public var maxBolusMilliunits: Read<Int>?
    /// Milliunits an hour.
    public var basalLimitMilliunits: Read<Int>?
    public var controlIQ: Read<ControlIQSettings>?
    public var sleepSchedules: Read<[ControlIQSleepSchedule]>?
    /// The low-insulin alert and Auto-Off.
    public var alarms: Read<PumpUserSettings>?
    public var glucoseAlerts: Read<PumpCGMGlucoseAlerts>?
    public var rateAlerts: Read<PumpCGMRateAlerts>?
    public var outOfRangeAlert: Read<PumpCGMOutOfRangeAlert>?
    public var reminders: Read<PumpReminders>?
    public var snooze: Read<PumpAlertSnooze>?
    public var sounds: Read<PumpSounds>?
    public var cgmSound: Read<PumpCGMSound>?
    public var quickBolus: Read<QuickBolusSettings>?

    public init(model: PumpModel) { self.model = model }

    /// What `state` holds. Every profile when they have all been read, else the active one.
    public init(_ state: PumpState) {
        func read<A, B>(_ observed: Observed<A>?, _ value: (A) -> B) -> Read<B>? {
            observed.map { Read(value($0.value), at: Self.wholeSecond($0.receivedAt)) }
        }
        func milli(_ units: Double) -> Int { PersonalProfiles.milliunits(units) }
        model = state.model
        if let all = state.personalProfiles, let active = all.value.first(where: \.isActive) {
            profiles = Read(
                Profiles(active: active.name, list: all.value.map(Profile.init), onlyActive: false),
                at: Self.wholeSecond(all.receivedAt))
        } else {
            profiles = read(state.profile) { Profiles(active: $0.name, list: [Profile($0)], onlyActive: true) }
        }
        maxBolusMilliunits =
            read(state.maxBolusUnits, milli) ?? read(state.bolusCalculator) { milli($0.maxBolusUnits) }
        basalLimitMilliunits = read(state.maxBasalUnitsPerHour, milli)
        controlIQ = read(state.controlIQSettings) { $0 }
        sleepSchedules = read(state.sleepSchedules) { $0 }
        alarms = read(state.pumpSettings) { $0 }
        glucoseAlerts = read(state.cgmGlucoseAlerts) { $0 }
        rateAlerts = read(state.cgmRateAlerts) { $0 }
        outOfRangeAlert = read(state.cgmOutOfRangeAlert) { $0 }
        reminders = read(state.reminders) { $0 }
        snooze = read(state.alertSnooze) { $0 }
        sounds = read(state.pumpSounds) { $0 }
        cgmSound = read(state.cgmAlertSound) { $0 }
        quickBolus = read(state.quickBolus) { $0 }
    }

    /// The file keeps whole seconds.
    static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    /// Nothing of the pump's was read.
    public var isEmpty: Bool { readAt == nil }

    /// When its oldest setting was read.
    public var readAt: Date? {
        [
            profiles?.at, maxBolusMilliunits?.at, basalLimitMilliunits?.at, controlIQ?.at, sleepSchedules?.at,
            alarms?.at,
            glucoseAlerts?.at, rateAlerts?.at, outOfRangeAlert?.at, reminders?.at, snooze?.at, sounds?.at, cgmSound?.at,
            quickBolus?.at
        ].compactMap { $0 }.min()
    }

    /// When the oldest of `group`'s settings was read; nil when it has none of them.
    public func readAt(_ group: PumpRestore.Group) -> Date? {
        let read: [Date?]
        switch group {
        case .limits: read = [maxBolusMilliunits?.at, basalLimitMilliunits?.at]
        case .profile, .activeProfile: read = [profiles?.at]
        case .controlIQ: read = [controlIQ?.at]
        case .sleepSchedules: read = [sleepSchedules?.at]
        case .lowInsulin: read = [alarms?.at]
        case .glucoseAlerts: read = [glucoseAlerts?.at, rateAlerts?.at, outOfRangeAlert?.at]
        case .reminders: read = [reminders?.at]
        case .sounds: read = [sounds?.at, cgmSound?.at, snooze?.at]
        case .buttonBolus: read = [quickBolus?.at]
        }
        return read.compactMap { $0 }.min()
    }

    /// The settings read more than `age` before `date`, by name, and when the oldest was: they may have changed since.
    public struct Old: Hashable, Sendable {
        public let names: [String]
        public let readAt: Date

        public init(names: [String], readAt: Date) {
            self.names = names
            self.readAt = readAt
        }
    }

    public func readLongBefore(_ date: Date, by age: TimeInterval) -> Old? {
        let groups: [(PumpRestore.Group, String)] =
            [(.activeProfile, "Profiles")]
            + [
                .limits, .controlIQ, .sleepSchedules, .lowInsulin, .glucoseAlerts, .reminders, .sounds, .buttonBolus
            ].map { ($0, $0.title) }
        let old = groups.compactMap { group, name in
            readAt(group).flatMap { date.timeIntervalSince($0) > age ? (name, $0) : nil }
        }
        return old.map(\.1).min().map { Old(names: old.map(\.0), readAt: $0) }
    }

    /// Two of the pump's profiles have one name, so a backup can't tell them apart.
    public var hasProfilesOfOneName: Bool {
        let names = profiles?.value.list.map(\.name) ?? []
        return Set(names).count != names.count
    }

    /// What isn't in it, by name, for the screens that say so.
    public var missing: [String] {
        var names: [String] = []
        if profiles == nil { names.append("Profiles") }
        if profiles?.value.onlyActive == true { names.append("Profiles other than the active one") }
        if maxBolusMilliunits == nil { names.append(DeliveryLimitsCopy.maxBolus) }
        if basalLimitMilliunits == nil { names.append(DeliveryLimitsCopy.basalLimit) }
        if controlIQ == nil { names.append(PumpRestore.Group.controlIQ.title) }
        if sleepSchedules == nil { names.append(PumpRestore.Group.sleepSchedules.title) }
        if alarms == nil { names.append(PumpRestore.Group.lowInsulin.title) }
        if glucoseAlerts == nil || rateAlerts == nil || outOfRangeAlert == nil {
            names.append(PumpRestore.Group.glucoseAlerts.title)
        }
        if reminders == nil { names.append(PumpRestore.Group.reminders.title) }
        if sounds == nil || cgmSound == nil || snooze == nil { names.append(PumpRestore.Group.sounds.title) }
        if quickBolus == nil { names.append(PumpRestore.Group.buttonBolus.title) }
        return names
    }

    /// This, with what it lacks taken from `earlier`, an earlier read of the same pump, each with its own time.
    public func filled(from earlier: PumpSettingsBackup?) -> PumpSettingsBackup {
        guard let earlier, earlier.model == model else { return self }
        var whole = self
        whole.profiles = Self.profiles(profiles, earlier.profiles)
        whole.maxBolusMilliunits = maxBolusMilliunits ?? earlier.maxBolusMilliunits
        whole.basalLimitMilliunits = basalLimitMilliunits ?? earlier.basalLimitMilliunits
        whole.controlIQ = controlIQ ?? earlier.controlIQ
        whole.sleepSchedules = sleepSchedules ?? earlier.sleepSchedules
        whole.alarms = alarms ?? earlier.alarms
        whole.glucoseAlerts = glucoseAlerts ?? earlier.glucoseAlerts
        whole.rateAlerts = rateAlerts ?? earlier.rateAlerts
        whole.outOfRangeAlert = outOfRangeAlert ?? earlier.outOfRangeAlert
        whole.reminders = reminders ?? earlier.reminders
        whole.snooze = snooze ?? earlier.snooze
        whole.sounds = sounds ?? earlier.sounds
        whole.cgmSound = cgmSound ?? earlier.cgmSound
        whole.quickBolus = quickBolus ?? earlier.quickBolus
        return whole
    }

    /// The active one alone, once the others are known, would be a step back: it takes its place among them, and they are
    /// as old as the list. One that isn't among them was made or renamed since: it joins them, as the rest may be nowhere
    /// else. With no room for it, the list isn't the pump's any more.
    private static func profiles(_ now: Read<Profiles>?, _ earlier: Read<Profiles>?) -> Read<Profiles>? {
        guard let now else { return earlier }
        guard now.value.onlyActive, let earlier, !earlier.value.onlyActive, let active = now.value.list.first else {
            return now
        }
        guard now.at >= earlier.at else { return earlier }
        var whole = earlier
        if let index = earlier.value.list.firstIndex(where: { $0.name == active.name }) {
            whole.value.list[index] = active
        } else {
            guard earlier.value.list.count < PersonalProfiles.maxProfiles else { return now }
            whole.value.list.append(active)
        }
        whole.value.active = active.name
        return whole
    }

    /// The same settings, whenever each was read: what tells a backup worth making from one that says nothing new.
    public func sameSettings(as other: PumpSettingsBackup) -> Bool { undatedForDigest == other.undatedForDigest }

    /// It without the times, the same for the same settings.
    public var undatedForDigest: PumpSettingsBackup {
        let day = Date(timeIntervalSince1970: 0)
        var copy = self
        copy.profiles?.at = day
        copy.maxBolusMilliunits?.at = day
        copy.basalLimitMilliunits?.at = day
        copy.controlIQ?.at = day
        copy.sleepSchedules?.at = day
        copy.alarms?.at = day
        copy.glucoseAlerts?.at = day
        copy.rateAlerts?.at = day
        copy.outOfRangeAlert?.at = day
        copy.reminders?.at = day
        copy.snooze?.at = day
        copy.sounds?.at = day
        copy.cgmSound?.at = day
        copy.quickBolus?.at = day
        // The pump lists its profiles by slot, which moves as another is made active.
        copy.profiles?.value.list.sort { $0.name < $1.name }
        return copy
    }

    /// Whether its parts fit together, for a file whose every value could be read: names once each, the active profile
    /// among them, segments from midnight and one to a start. What each value may be is checked before it is sent.
    public var isWellFormed: Bool {
        if let profiles = profiles?.value {
            let names = profiles.list.map(\.name)
            guard !hasProfilesOfOneName, names.contains(profiles.active),
                names.count <= PersonalProfiles.maxProfiles
            else { return false }
            for profile in profiles.list {
                let starts = profile.segments.map(\.startMinute)
                guard starts == Set(starts).sorted(), starts.first ?? 0 == 0,
                    starts.allSatisfy((0..<(24 * 60)).contains), starts.count <= PersonalProfiles.maxSegments
                else { return false }
            }
        }
        if let reminders = reminders?.value, reminders.mealBolus.count != PumpAlertRules.mealReminderCount {
            return false
        }
        return true
    }
}

extension PumpSettingsBackup.Profile {
    public init(_ profile: InsulinDeliveryProfile) {
        self.init(
            name: profile.name, insulinDurationMinutes: profile.insulinDurationMinutes,
            carbEntryEnabled: profile.carbEntryEnabled, segments: profile.segments.map(ProfileSegmentValues.init))
    }

    init(_ profile: PersonalProfile) {
        self.init(
            name: profile.name, insulinDurationMinutes: profile.insulinDurationMinutes,
            carbEntryEnabled: profile.carbEntryEnabled, segments: profile.segments.map(ProfileSegmentValues.init))
    }
}
