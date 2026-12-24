import Foundation

/// One personal profile as the pump reports it: its place in the pump's list, its bolus settings and every time
/// segment, each field nil where the pump marks it unset.
public struct PersonalProfile: Sendable, Hashable, Codable, Identifiable {
    /// The pump's ID for the profile (not its slot). 0 is a valid ID.
    public var profileID: Int
    /// Its place in the pump's list (ProfileStatus), 0 the active profile. Every write names it beside the ID.
    public var slot: Int
    public var name: String
    public var insulinDurationMinutes: Int
    public var carbEntryEnabled: Bool
    /// In the pump's order: a segment's place here is the index a segment write names.
    public var segments: [InsulinDeliveryProfile.Segment]
    /// The highest basal, milliunits an hour, the pump sent for a segment it marks as having none; nil when it sent
    /// none. Never shown: only the basal limit is checked against it (`DeliveryLimits.highestBasalMilliunits`).
    public var unmarkedBasalMilliunits: Int?

    public init(
        profileID: Int, slot: Int, name: String, insulinDurationMinutes: Int, carbEntryEnabled: Bool,
        segments: [InsulinDeliveryProfile.Segment], unmarkedBasalMilliunits: Int? = nil
    ) {
        self.profileID = profileID
        self.slot = slot
        self.name = name
        self.insulinDurationMinutes = insulinDurationMinutes
        self.carbEntryEnabled = carbEntryEnabled
        self.segments = segments
        self.unmarkedBasalMilliunits = unmarkedBasalMilliunits
    }

    public var id: Int { profileID }
    public var isActive: Bool { slot == 0 }

    /// A segment with the index the pump knows it by.
    public struct IndexedSegment: Sendable, Hashable, Identifiable {
        public let index: Int
        public let segment: InsulinDeliveryProfile.Segment
        public var id: Int { index }
    }

    /// The segments by start time, as the screens list them, each with the index the pump knows it by.
    public var segmentsByStart: [IndexedSegment] {
        segments.enumerated().map { IndexedSegment(index: $0.offset, segment: $0.element) }
            .sorted { $0.segment.startMinute < $1.segment.startMinute }
    }

    /// The basal the profile gives over a day, units: each segment's rate until the next one starts, the last
    /// until midnight. Nil while any segment has no basal, or there is none.
    public var totalDailyBasalUnits: Double? {
        let sorted = segmentsByStart.map(\.segment)
        guard !sorted.isEmpty else { return nil }
        var milliunitMinutes = 0
        for (i, segment) in sorted.enumerated() {
            guard let basal = segment.basalUnitsPerHour else { return nil }
            let end = i + 1 < sorted.count ? sorted[i + 1].startMinute : 24 * 60
            milliunitMinutes += PersonalProfiles.milliunits(basal) * max(0, end - segment.startMinute)
        }
        return Double(milliunitMinutes) / 60 / 1000
    }

    /// Every segment has a basal rate, a carb ratio, a correction factor and a target, and carbs are on: what
    /// Control-IQ needs of the active profile.
    public var isComplete: Bool {
        carbEntryEnabled && !segments.isEmpty
            && segments.allSatisfy {
                $0.basalUnitsPerHour != nil && $0.carbRatio != nil && $0.insulinSensitivity != nil
                    && $0.targetMgdl != nil
            }
    }

    /// Every segment has a carb ratio (false with none), which carbs on needs.
    public var everySegmentHasACarbRatio: Bool { !segments.isEmpty && segments.allSatisfy { $0.carbRatio != nil } }
}

/// A time segment as edited or written: the pump's units, each nil while unset.
public struct ProfileSegmentValues: Sendable, Hashable, Codable {
    /// Minutes after the pump's midnight.
    public var startMinute: Int
    /// Milliunits an hour.
    public var basalMilliunits: Int?
    /// Thousandths of a gram per unit, as the pump keeps it.
    public var carbRatioMilli: UInt32?
    public var targetMgdl: Int?
    /// mg/dL per unit.
    public var correctionFactor: Int?

    public init(
        startMinute: Int, basalMilliunits: Int? = nil, carbRatioMilli: UInt32? = nil, targetMgdl: Int? = nil,
        correctionFactor: Int? = nil
    ) {
        self.startMinute = startMinute
        self.basalMilliunits = basalMilliunits
        self.carbRatioMilli = carbRatioMilli
        self.targetMgdl = targetMgdl
        self.correctionFactor = correctionFactor
    }

    /// A segment as read, converted back to the pump's units by rounding.
    public init(_ segment: InsulinDeliveryProfile.Segment) {
        self.init(
            startMinute: segment.startMinute,
            basalMilliunits: segment.basalUnitsPerHour.map(PersonalProfiles.milliunits),
            carbRatioMilli: segment.carbRatio.map { UInt32(PersonalProfiles.milliunits($0)) },
            targetMgdl: segment.targetMgdl, correctionFactor: segment.insulinSensitivity)
    }
}

/// The fields a segment write sets: its change mask (start time bit 4).
public struct ProfileSegmentFields: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let basal = ProfileSegmentFields(rawValue: 1 << 0)
    public static let carbRatio = ProfileSegmentFields(rawValue: 1 << 1)
    public static let target = ProfileSegmentFields(rawValue: 1 << 2)
    public static let correctionFactor = ProfileSegmentFields(rawValue: 1 << 3)
    public static let startTime = ProfileSegmentFields(rawValue: 1 << 4)
}

/// The bolus settings a write sets: bit 0 the insulin duration, bit 2 carbs. Bit 1 (the max bolus) is never set:
/// the max bolus is set with the delivery limits.
public struct ProfileBolusSettingsFields: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let insulinDuration = ProfileBolusSettingsFields(rawValue: 1 << 0)
    public static let carbEntry = ProfileBolusSettingsFields(rawValue: 1 << 2)
}

/// What a segment write does (its operation byte).
public enum ProfileSegmentOperation: Int, Sendable, Hashable, Codable {
    case modify = 0
    case add = 1
    case delete = 2
}

/// A new profile before the pump has it: it is kept on the phone until its first segment is saved, which creates it
/// with that segment in one write.
public struct ProfileDraft: Sendable, Hashable {
    public var name: String
    public var insulinDurationMinutes: Int
    public var carbEntryEnabled: Bool

    /// A draft named `name`: 5 hours, and carbs as the active profile has them (on with none).
    public init(name: String, active: PersonalProfile?) {
        self.name = name
        insulinDurationMinutes = PersonalProfiles.defaultInsulinDurationMinutes
        carbEntryEnabled = active?.carbEntryEnabled ?? true
    }
}

/// One profile write, each a single message.
public enum ProfileWrite: Sendable, Hashable {
    /// A new profile with its first segment (at midnight) and bolus settings.
    case create(name: String, firstSegment: ProfileSegmentValues, insulinDurationMinutes: Int, carbEntry: Bool)
    /// A copy of a profile under a new name.
    case duplicate(sourceID: Int, name: String)
    case rename(profileID: Int, slot: Int, name: String)
    case delete(profileID: Int, slot: Int)
    case activate(profileID: Int, slot: Int)
    /// A segment added, changed or deleted. `index` is the pump's for a change or delete, and 0 for an add.
    /// `original` is the segment a change was made from: its marked fields were worked out against it, so the change
    /// goes only while the pump still has that segment at `index`.
    case segment(
        profileID: Int, slot: Int, index: Int, operation: ProfileSegmentOperation, values: ProfileSegmentValues,
        fields: ProfileSegmentFields, original: ProfileSegmentValues? = nil)
    case bolusSettings(
        profileID: Int, slot: Int, insulinDurationMinutes: Int, carbEntry: Bool, fields: ProfileBolusSettingsFields)

    /// The gate it goes through: activating has its own, as it changes delivery whatever the profile holds.
    public var gatedWrite: GatedPumpWrite {
        if case .activate = self { return .activateProfile }
        return .editProfiles
    }
}

/// Why the pump said no to a profile write, from its reply's status type (byte 1). The meanings aren't confirmed on
/// a Mobi.
public enum ProfileWriteRefusal: Int, Sendable, Hashable {
    case invalidOperation = 0
    case valuesOutOfRange = 1
}

/// Why faBolus sent nothing for a profile write.
public enum ProfileWriteHold: Sendable, Hashable {
    /// No pump whose profiles are edited from the phone is connected.
    case notConnected
    /// A bolus is under way or being prepared: activating or editing a profile can change delivery at once.
    case bolus
    /// Another profile write is still out, with its read after, or a temp rate write.
    case busy
    /// No whole read of the profiles since the last change, or the profile isn't where the screen showed it.
    case notRead
    /// A value outside what faBolus or TandemKit lets through (a basal over 15 U/hr, say), so no request was made.
    case outOfRange
    /// The screens' own limits: six profiles at most, and never the active one deleted or made active again.
    case limit
    /// Another profile has the name asked for.
    case nameTaken
    /// The profile has 16 segments, or one that starts then.
    case tooManySegments, startTimeTaken
}

/// How a profile write went: the write's outcome, the pump's reason when it gave one, and for a new profile or a
/// copy, the profile the read after it found.
public struct ProfileWriteResult: Sendable, Hashable {
    public let outcome: PumpWriteOutcome
    public let refusal: ProfileWriteRefusal?
    /// Why nothing was sent, when faBolus held it back itself.
    public let held: ProfileWriteHold?
    /// A profile in the read after the write that wasn't in the read before it, with the name asked for.
    public let created: PersonalProfile?
    /// Every slot as the read after the write found them; nil when that read didn't come in whole. The words come
    /// from this, not from the app's copy, which hears of the read a moment later.
    public let after: [PersonalProfile]?

    public init(
        outcome: PumpWriteOutcome, refusal: ProfileWriteRefusal? = nil, created: PersonalProfile? = nil,
        after: [PersonalProfile]? = nil, held: ProfileWriteHold? = nil
    ) {
        self.outcome = outcome
        self.refusal = refusal
        self.held = held
        self.created = created
        self.after = after
    }
}

/// The personal profiles screens' rules. The ranges are the ones a Mobi is expected to take, not confirmed on one;
/// the pump enforces its own as well.
public enum PersonalProfiles {
    public static let maxProfiles = 6
    public static let maxSegments = 16
    public static let nameMaxLength = 16
    /// A segment's basal, milliunits an hour: 0, or 0.1 to 15 U/hr in steps of 0.001.
    public static let basalMilliunitsRange: ClosedRange<Int> = 100...15_000
    public static let correctionFactorRange: ClosedRange<Int> = 1...600
    /// Grams per unit, thousandths: 1 to 300, one decimal below 10 and whole from 10.
    public static let carbRatioMilliRange: ClosedRange<UInt32> = 1_000...300_000
    public static let targetRange: ClosedRange<Int> = 70...250
    /// Minutes: 2 to 8 hours, to the minute.
    public static let insulinDurationRange: ClosedRange<Int> = 120...480
    public static let defaultInsulinDurationMinutes = 300
    /// With Control-IQ on, the target and the insulin duration are fixed at these.
    public static let controlIQTargetMgdl = 110
    public static let controlIQInsulinDurationMinutes = 300

    static func milliunits(_ units: Double) -> Int { Int((units * 1000).rounded()) }

    // MARK: Names

    /// A name as typed, kept to what is allowed: ASCII letters and digits, single spaces, no leading space, at most
    /// 16 characters. Anything else typed is dropped.
    public static func filteredName(_ text: String) -> String {
        var result = ""
        for character in text where result.count < nameMaxLength {
            guard character.isASCII, character.isLetter || character.isNumber || character == " " else { continue }
            if character == " ", result.isEmpty || result.hasSuffix(" ") { continue }
            result.append(character)
        }
        return result
    }

    /// The name a save sends: the filtered name without trailing spaces.
    public static func savedName(_ typed: String) -> String {
        var name = filteredName(typed)
        while name.hasSuffix(" ") { name.removeLast() }
        return name
    }

    public enum NameProblem: Sendable, Hashable {
        case empty
        /// A rename to the name it has.
        case unchanged
        /// Another profile has it, exactly.
        case taken
    }

    /// Why `typed` can't be saved as a profile's name, if it can't. `original` is the name being changed, nil for
    /// a new profile or a copy.
    public static func nameProblem(_ typed: String, original: String?, existing: [String]) -> NameProblem? {
        let name = savedName(typed)
        if name.isEmpty { return .empty }
        if name == original { return .unchanged }
        if existing.contains(name) { return .taken }
        return nil
    }

    // MARK: Values

    /// A number typed with at most `maxDecimals` decimals (up to 3), in thousandths, worked out on the digits so
    /// nothing is lost to floating point. Nil for anything else.
    static func thousandths(_ text: String, maxDecimals: Int) -> Int? {
        let typed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = typed.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count) else { return nil }
        let whole = parts[0]
        let fraction = parts.count == 2 ? parts[1] : ""
        guard !(whole.isEmpty && fraction.isEmpty), whole.count <= 6, fraction.count <= min(maxDecimals, 3),
            (whole + fraction).allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        let padded = fraction + String(repeating: "0", count: 3 - fraction.count)
        return (Int(whole) ?? 0) * 1000 + (Int(padded) ?? 0)
    }

    /// A basal typed in units an hour, as milliunits, or nil when it isn't one the screen takes: 0, or 0.1 to 15
    /// with up to three decimals.
    public static func basalMilliunits(_ text: String) -> Int? {
        guard let value = thousandths(text, maxDecimals: 3), isValidBasal(value) else { return nil }
        return value
    }

    public static func isValidBasal(_ milliunits: Int) -> Bool {
        milliunits == 0 || basalMilliunitsRange.contains(milliunits)
    }

    /// Every value a segment write would set is one the screens take: checked again before anything is built, so
    /// no caller sends past them (TandemKit also refuses a basal over 15 U/hr, but that should never be what stops
    /// it).
    public static func isSendable(_ values: ProfileSegmentValues) -> Bool {
        (0..<(24 * 60)).contains(values.startMinute) && (values.basalMilliunits.map(isValidBasal) ?? true)
            && (values.carbRatioMilli.map(isValidCarbRatio) ?? true)
            && (values.correctionFactor.map(correctionFactorRange.contains) ?? true)
            && (values.targetMgdl.map(targetRange.contains) ?? true)
    }

    /// A carb ratio typed in grams per unit, as thousandths, or nil when it isn't one the screen takes: 1 to 300,
    /// one decimal below 10 and whole numbers from 10.
    public static func carbRatioMilli(_ text: String) -> UInt32? {
        guard let value = thousandths(text, maxDecimals: 1), value >= 0 else { return nil }
        let milli = UInt32(value)
        guard isValidCarbRatio(milli) else { return nil }
        return milli
    }

    public static func isValidCarbRatio(_ milli: UInt32) -> Bool {
        carbRatioMilliRange.contains(milli) && (milli < 10_000 || milli % 1000 == 0)
    }

    /// A correction factor typed in the user's glucose unit, as mg/dL per unit, or nil outside 1 to 600 mg/dL.
    public static func correctionFactor(_ text: String, unit: GlucoseUnit) -> Int? {
        guard let mgdl = unit.parse(text.trimmingCharacters(in: .whitespaces)), correctionFactorRange.contains(mgdl)
        else { return nil }
        return mgdl
    }

    /// The targets offered, mg/dL; a screen shows each in the user's unit.
    public static let targetChoices: [Int] = Array(targetRange)

    /// Milliunits an hour as the screens write them: units with no more decimals than needed, up to three.
    public static func basalText(_ milliunits: Int) -> String {
        let fraction = milliunits % 1000
        guard fraction != 0 else { return "\(milliunits / 1000)" }
        var digits = String(format: "%03d", fraction)
        while digits.hasSuffix("0") { digits.removeLast() }
        return "\(milliunits / 1000).\(digits)"
    }

    /// A carb ratio as the screens write it: one decimal below 10, whole from 10 (rounded).
    public static func carbRatioText(_ milli: UInt32) -> String {
        if milli < 10_000 {
            let tenths = (Int(milli) + 50) / 100
            return "\(tenths / 10).\(tenths % 10)"
        }
        return "\((Int(milli) + 500) / 1000)"
    }

    // MARK: Segments

    public enum SegmentRefusal: Sendable, Hashable {
        /// No basal, or carbs are on and there is no carb ratio.
        case basalRequired(carbRatioToo: Bool)
        /// A value outside the screen's ranges.
        case outOfRange
        /// A value the profile has can't be emptied: the write would set it to zero.
        case cannotEmpty
        case basalAboveLimit(limitMilliunits: Int)
        case startTimeTaken
        /// A new profile's first segment starts at midnight.
        case firstSegmentAtMidnight
        case tooManySegments
    }

    /// What the screen asks before a save that may go on.
    public enum SegmentQuestion: Sendable, Hashable {
        /// A target with no correction factor, or the other way round: no correction bolus from this segment.
        case correctionFactorMissing, targetMissing
        /// A basal of 0 where there was one.
        case zeroBasal
    }

    public enum SegmentCheck: Sendable, Hashable {
        case refused(SegmentRefusal)
        /// May be saved once each question is answered; none when it may be saved as it is.
        case ask([SegmentQuestion])
    }

    /// Checks a segment before it is saved. `index` is the pump's index of the segment being changed, nil for a new
    /// one; `profile` is nil for a new profile's first segment.
    public static func check(
        _ values: ProfileSegmentValues, index: Int?, in profile: PersonalProfile?, carbEntry: Bool,
        basalLimitMilliunits: Int?
    ) -> SegmentCheck {
        let original = index.flatMap { i in profile?.segments.indices.contains(i) == true ? profile?.segments[i] : nil }
        let others = (profile?.segments ?? []).enumerated().filter { $0.offset != index }.map(\.element)
        guard values.basalMilliunits != nil, !carbEntry || values.carbRatioMilli != nil else {
            return .refused(.basalRequired(carbRatioToo: carbEntry))
        }
        guard (0..<(24 * 60)).contains(values.startMinute), values.basalMilliunits.map(isValidBasal) ?? true,
            values.carbRatioMilli.map(isValidCarbRatio) ?? true,
            values.correctionFactor.map(correctionFactorRange.contains) ?? true,
            values.targetMgdl.map(targetRange.contains) ?? true
        else { return .refused(.outOfRange) }
        if let original {
            let emptied =
                (original.carbRatio != nil && values.carbRatioMilli == nil)
                || (original.insulinSensitivity != nil && values.correctionFactor == nil)
                || (original.targetMgdl != nil && values.targetMgdl == nil)
            if emptied { return .refused(.cannotEmpty) }
        }
        if profile == nil, values.startMinute != 0 { return .refused(.firstSegmentAtMidnight) }
        if let profile, index == nil, profile.segments.count >= maxSegments { return .refused(.tooManySegments) }
        if let limit = basalLimitMilliunits, let basal = values.basalMilliunits, basal > limit {
            return .refused(.basalAboveLimit(limitMilliunits: limit))
        }
        if others.contains(where: { $0.startMinute == values.startMinute }) { return .refused(.startTimeTaken) }
        var questions: [SegmentQuestion] = []
        switch (values.targetMgdl, values.correctionFactor) {
        case (.some, nil): questions.append(.correctionFactorMissing)
        case (nil, .some): questions.append(.targetMissing)
        default: break
        }
        if values.basalMilliunits == 0, original?.basalUnitsPerHour.map(milliunits) != 0 {
            questions.append(.zeroBasal)
        }
        return .ask(questions)
    }

    /// The target a segment save sends while Control-IQ is on, when the screen shows it fixed. A new segment (a new
    /// profile's first included) is sent Control-IQ's 110 mg/dL, marked as set: faBolus's choice. An existing
    /// segment keeps the target it has, and one with none stays unset, so a save never writes a target the user
    /// didn't touch.
    public static func controlIQTarget(keeping original: InsulinDeliveryProfile.Segment?, isNew: Bool) -> Int? {
        isNew ? controlIQTargetMgdl : original?.targetMgdl
    }

    /// The fields a write of `values` sets: each one that differs from `original` (every one set, for a new
    /// segment) and, for a new segment or a moved one, the start time. An unset value is never sent as set.
    public static func changedFields(
        _ values: ProfileSegmentValues, from original: InsulinDeliveryProfile.Segment?
    ) -> ProfileSegmentFields {
        let before = original.map(ProfileSegmentValues.init)
        var fields: ProfileSegmentFields = []
        if values.basalMilliunits != nil, values.basalMilliunits != before?.basalMilliunits { fields.insert(.basal) }
        if values.carbRatioMilli != nil, values.carbRatioMilli != before?.carbRatioMilli { fields.insert(.carbRatio) }
        if values.targetMgdl != nil, values.targetMgdl != before?.targetMgdl { fields.insert(.target) }
        if values.correctionFactor != nil, values.correctionFactor != before?.correctionFactor {
            fields.insert(.correctionFactor)
        }
        if before?.startMinute != values.startMinute { fields.insert(.startTime) }
        return fields
    }

    /// The write that saves `values`: a new profile's first segment creates it; otherwise an add or a change.
    public static func segmentWrite(
        _ values: ProfileSegmentValues, index: Int?, in profile: PersonalProfile?, draft: ProfileDraft?
    ) -> ProfileWrite? {
        guard let profile else {
            guard let draft else { return nil }
            return .create(
                name: savedName(draft.name), firstSegment: values, insulinDurationMinutes: draft.insulinDurationMinutes,
                carbEntry: draft.carbEntryEnabled)
        }
        let original = index.flatMap { profile.segments.indices.contains($0) ? profile.segments[$0] : nil }
        return .segment(
            profileID: profile.profileID, slot: profile.slot, index: original == nil ? 0 : index ?? 0,
            operation: original == nil ? .add : .modify, values: values, fields: changedFields(values, from: original),
            original: original.map(ProfileSegmentValues.init))
    }

    /// The write that deletes the segment at `index`: its values as they are, nothing marked changed. Never the
    /// midnight segment, which every profile keeps.
    public static func segmentDeletion(index: Int, in profile: PersonalProfile) -> ProfileWrite? {
        guard profile.segments.indices.contains(index), profile.segments[index].startMinute != 0 else { return nil }
        return .segment(
            profileID: profile.profileID, slot: profile.slot, index: index, operation: .delete,
            values: ProfileSegmentValues(profile.segments[index]), fields: [])
    }

    // MARK: Profiles

    public static func canAddProfile(count: Int) -> Bool { count < maxProfiles }

    /// With Control-IQ on, a profile is made active only when it is complete (`PersonalProfile.isComplete`). The
    /// active profile isn't activated again.
    public static func canActivate(_ profile: PersonalProfile, controlIQOn: Bool) -> Bool {
        !profile.isActive && (!controlIQOn || profile.isComplete)
    }

    /// The active profile is never deleted.
    public static func canDelete(_ profile: PersonalProfile) -> Bool { !profile.isActive }

    public static func canAddSegment(to profile: PersonalProfile) -> Bool { profile.segments.count < maxSegments }

    // MARK: Bolus settings

    public enum BolusSettingsRefusal: Sendable, Hashable {
        /// With Control-IQ on, the insulin duration and carbs are fixed.
        case controlIQOn
        case durationOutOfRange
        /// Carbs on needs a carb ratio in every segment.
        case carbRatioMissing
        /// Nothing changed.
        case unchanged
    }

    /// Why bolus settings can't be saved, if they can't. `profile` is nil for a draft, which has no segments yet:
    /// its first segment asks for a carb ratio when carbs are on.
    public static func checkBolusSettings(
        insulinDurationMinutes: Int, carbEntry: Bool, profile: PersonalProfile?, controlIQOn: Bool
    ) -> BolusSettingsRefusal? {
        if controlIQOn { return .controlIQOn }
        guard insulinDurationRange.contains(insulinDurationMinutes) else { return .durationOutOfRange }
        guard let profile else { return nil }
        if carbEntry, !profile.carbEntryEnabled, !profile.everySegmentHasACarbRatio { return .carbRatioMissing }
        if insulinDurationMinutes == profile.insulinDurationMinutes, carbEntry == profile.carbEntryEnabled {
            return .unchanged
        }
        return nil
    }

    /// The write that saves a profile's bolus settings, marking what changed.
    public static func bolusSettingsWrite(
        insulinDurationMinutes: Int, carbEntry: Bool, profile: PersonalProfile
    ) -> ProfileWrite {
        var fields: ProfileBolusSettingsFields = []
        if insulinDurationMinutes != profile.insulinDurationMinutes { fields.insert(.insulinDuration) }
        if carbEntry != profile.carbEntryEnabled { fields.insert(.carbEntry) }
        return .bolusSettings(
            profileID: profile.profileID, slot: profile.slot, insulinDurationMinutes: insulinDurationMinutes,
            carbEntry: carbEntry, fields: fields)
    }
}

/// faBolus's words for the personal profiles.
public enum ProfilesCopy {
    public static let title = "Personal profiles"
    public static let active = "Active"
    public static let none = "The pump has no profiles yet."
    public static let reading = "Reading the profiles from the pump…"
    public static let notRead = "The profiles couldn't be read. faBolus tries again while this screen is open."
    public static let newProfile = "New profile"
    public static let full = "The pump holds six profiles at most. Delete one to add another."
    public static let options = "Options"
    public static let makeActive = "Make active"
    public static let rename = "Rename"
    public static let copy = "Make a copy"
    public static let delete = "Delete"
    public static let segments = "Time segments"
    public static let addSegment = "Add a segment"
    public static let noSegments = "No segments yet. Add the first one, from midnight, to create the profile."
    public static let bolusSettings = "Bolus settings"
    public static let dailyBasal = "Basal per day"
    public static let notSet = "Not set"

    public static let name = "Name"
    public static let nameHint = "Up to 16 letters, digits and spaces."
    public static let next = "Next"
    public static let save = "Save"
    public static let renameTitle = "Rename profile"
    public static let copyTitle = "Name the copy"
    public static func nameProblem(_ problem: PersonalProfiles.NameProblem) -> String? {
        switch problem {
        case .empty, .unchanged: return nil
        case .taken: return "Another profile already has that name."
        }
    }

    public static let start = "Starts at"
    public static let basal = "Basal rate"
    public static let carbRatio = "Carb ratio"
    public static let correctionFactor = "Correction factor"
    public static let target = "Target"
    public static let newSegment = "New segment"
    public static let segment = "Segment"
    public static let deleteSegment = "Delete segment"
    public static let unitsPerHour = "U/hr"
    public static let gramsPerUnit = "g per unit"
    public static func perUnit(_ unit: GlucoseUnit) -> String { "\(unitName(unit)) per unit" }
    public static func unitName(_ unit: GlucoseUnit) -> String {
        switch unit {
        case .mgdl: return "mg/dL"
        }
    }
    public static func fixedTarget(_ unit: GlucoseUnit) -> String {
        "Control-IQ uses a target of \(unit.format(mgdl: PersonalProfiles.controlIQTargetMgdl)) \(unitName(unit)) "
            + "while it's on, so it can't be changed here."
    }
    public static let firstAtMidnight = "A profile's first segment runs from midnight."

    public static func refusal(_ refusal: PersonalProfiles.SegmentRefusal) -> String {
        switch refusal {
        case .basalRequired(let carbRatioToo):
            return carbRatioToo
                ? "Enter a basal rate and a carb ratio to save this segment."
                : "Enter a basal rate to save this segment."
        case .outOfRange: return "A value is outside what the pump takes."
        case .cannotEmpty: return "A value the segment has can't be emptied. Enter a new one instead."
        case .basalAboveLimit(let limit):
            return "That basal rate is over your basal limit of \(PersonalProfiles.basalText(limit)) U/hr."
        case .startTimeTaken: return "Another segment already starts then. Choose a different time."
        case .firstSegmentAtMidnight: return firstAtMidnight
        case .tooManySegments: return "A profile holds 16 segments at most."
        }
    }

    public static func question(_ question: PersonalProfiles.SegmentQuestion) -> String {
        switch question {
        case .correctionFactorMissing:
            return "Without a correction factor, this segment gives no correction bolus. Save it anyway?"
        case .targetMissing: return "Without a target, this segment gives no correction bolus. Save it anyway?"
        case .zeroBasal: return "At 0 U/hr the pump gives no basal insulin during this segment. Save it anyway?"
        }
    }

    public static let saveAnyway = "Save"
    public static let goBack = "Go back"
    public static func deleteSegmentQuestion(_ start: String) -> String {
        "Delete the segment that starts at \(start)?"
    }
    public static let segmentGone = "This segment isn't in the pump's profile any more. Go back to see what it has."

    public static let insulinDuration = "Insulin duration"
    public static let carbs = "Carbs"
    public static let fixedBolusSettings =
        "While Control-IQ is on, the insulin duration stays at 5 hours and carbs stay on, so these can't be changed."
    public static func bolusRefusal(_ refusal: PersonalProfiles.BolusSettingsRefusal) -> String? {
        switch refusal {
        case .controlIQOn: return fixedBolusSettings
        case .durationOutOfRange: return "The insulin duration is 2 to 8 hours."
        case .carbRatioMissing: return "Every segment needs a carb ratio before carbs can be turned on."
        case .unchanged: return nil
        }
    }

    public static func activateQuestion(_ name: String) -> String {
        "Switch to \(name)? The pump delivers by its settings from now on."
    }
    public static let incompleteForControlIQ =
        "While Control-IQ is on, only a profile with carbs on and every segment's basal rate, carb ratio, correction "
        + "factor and target filled in can be made active."
    public static func deleteQuestion(_ name: String) -> String {
        "Delete \(name) from the pump? Its segments and settings go with it."
    }
    public static func copyQuestion(_ name: String) -> String {
        "Copy every setting of \(name) into a new profile? You'll name it next."
    }

    public static func activated(_ name: String) -> String { "\(name) is the active profile now." }
    /// Made active, with no whole read since to say which one the pump reports.
    public static let activatedNotRead =
        "The pump took the change. faBolus couldn't read the profiles since, so check here which one is active."
    public static func created(_ name: String) -> String { "\(name) is on the pump." }
    public static func copied(_ name: String) -> String { "The copy, \(name), is on the pump." }
    public static func renamed(_ name: String) -> String { "The profile is called \(name) now." }
    public static let deleted = "The profile is deleted."
    public static let segmentSaved = "The segment is saved."
    public static let segmentDeleted = "The segment is deleted."
    public static let bolusSettingsSaved = "The bolus settings are saved."
    public static let unconfirmed =
        "The pump didn't answer. faBolus read the profiles again: what shows is what the pump has."
    public static let notSent = "Nothing was sent to the pump."
    public static let settingsNotRead =
        "Nothing was sent: faBolus needs a recent read of Control-IQ and the basal limit first. Try again in a moment."

    /// Why faBolus sent nothing itself.
    public static func held(_ hold: ProfileWriteHold) -> String {
        switch hold {
        case .notConnected: return "Nothing was sent: the pump isn't connected."
        case .bolus: return "Nothing was sent while a bolus is under way or being set up. Try again once it's done."
        case .busy: return "Nothing was sent: another change to the pump is still going. Try again in a moment."
        case .notRead:
            return "Nothing was sent: faBolus couldn't confirm the pump's profiles are as shown. Check them and try "
                + "again."
        case .outOfRange: return "Nothing was sent: a value is outside what the pump takes."
        case .limit: return "Nothing was sent: the pump keeps six profiles at most and always keeps the active one."
        case .nameTaken: return "Nothing was sent: another profile on the pump already has that name."
        case .tooManySegments: return "Nothing was sent: the profile already holds 16 segments, the most it can."
        case .startTimeTaken: return "Nothing was sent: another segment of the profile already starts then."
        }
    }
    public static let createdNotSeen =
        "The pump took the new profile, but it isn't in the profiles read since. It shows here once the pump lists it."

    /// The pump's no, with its reason when it gave one.
    public static func notSaved(_ refusal: ProfileWriteRefusal?) -> String {
        switch refusal {
        case .invalidOperation: return "The pump didn't take that change: it can't make it now."
        case .valuesOutOfRange: return "The pump didn't take that change: a value is outside what it accepts."
        case nil: return "The pump didn't take that change."
        }
    }
}
