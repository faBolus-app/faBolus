import Foundation
import faBolusCore

/// How a profile write went, in faBolus's words.
public struct ProfileResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
    /// The profile a new profile or a copy became, as the read after it found it.
    public let profile: PersonalProfile?
    /// The pump's answer went missing: it may have made the change. A screen offers no second try of it.
    public let unconfirmed: Bool

    public init(succeeded: Bool, message: String, profile: PersonalProfile? = nil, unconfirmed: Bool = false) {
        self.succeeded = succeeded
        self.message = message
        self.profile = profile
        self.unconfirmed = unconfirmed
    }
}

// MARK: - Personal profiles

extension AppModel {
    /// The personal profiles are read and edited from the phone: a pump managed that way. Never a t:slim, whose
    /// profiles are on its own screen.
    public var offersProfiles: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.profiles)
    }

    /// Every profile, as the pump last reported them, the active one first; nil before the screens read them.
    public var personalProfiles: [PersonalProfile]? { pump.personalProfiles?.value }

    public func personalProfile(id: Int) -> PersonalProfile? { personalProfiles?.first { $0.profileID == id } }

    /// Control-IQ is on, as the pump last reported it: its rules fix the target and the bolus settings and limit
    /// which profile may be made active.
    public var controlIQOn: Bool { pump.controlIQ?.value.isEnabled == true }

    /// The pump's basal limit, milliunits an hour, which no segment's basal may pass.
    public var basalLimitMilliunits: Int? { pump.maxBasalUnitsPerHour.map { Int(($0.value * 1000).rounded()) } }

    /// The profiles screens opened or closed: the slots are read while they are open.
    public func watchProfiles(_ watched: Bool) async {
        guard offersProfiles else { return }
        await session.watchProfiles(watched)
    }

    /// Reads every slot again (the screens' retry). Returns whether a whole read came back.
    @discardableResult
    public func refreshProfiles() async -> Bool {
        guard offersProfiles else { return false }
        return await session.readProfiles()
    }

    /// Sends one profile write through the policy, then says how it went from the pump's answer and the read
    /// after it: what the pump has, never what was asked for.
    public func saveProfile(_ write: ProfileWrite) async -> ProfileResult {
        guard offersProfiles, screenAllows(write),
            AccessPolicy.evaluate(write.gatedWrite, surface: .phoneUI, context: access).allowed
        else { return ProfileResult(succeeded: false, message: ProfilesCopy.notSent) }
        let result = await session.writeProfile(write)
        switch result.outcome {
        case .accepted:
            return ProfileResult(succeeded: true, message: doneMessage(write, result), profile: result.created)
        case .unconfirmed:
            // A new profile the read after it finds is on the pump, whatever the lost answer said.
            if let created = result.created {
                return ProfileResult(succeeded: true, message: doneMessage(write, result), profile: created)
            }
            return ProfileResult(succeeded: false, message: ProfilesCopy.unconfirmed, unconfirmed: true)
        case .refused: return ProfileResult(succeeded: false, message: ProfilesCopy.notSaved(result.refusal))
        case .notSent:
            return ProfileResult(succeeded: false, message: result.held.map(ProfilesCopy.held) ?? ProfilesCopy.notSent)
        }
    }

    /// The screens' Control-IQ rules, checked again here so nothing reaches the pump that the screens wouldn't
    /// offer: with Control-IQ on, only a complete profile is made active and bolus settings aren't changed.
    private func screenAllows(_ write: ProfileWrite) -> Bool {
        switch write {
        case .activate(let id, _):
            guard let profile = personalProfile(id: id) else { return false }
            return PersonalProfiles.canActivate(profile, controlIQOn: controlIQOn)
        case .bolusSettings: return !controlIQOn
        default: return true
        }
    }

    /// The words for a write the pump took, naming what the read after it shows.
    private func doneMessage(_ write: ProfileWrite, _ result: ProfileWriteResult) -> String {
        // The session's read after the write: the app's copy may not have heard of it yet.
        let read = result.after ?? personalProfiles ?? []
        switch write {
        case .create:
            return result.created.map { ProfilesCopy.created($0.name) } ?? ProfilesCopy.createdNotSeen
        case .duplicate:
            return result.created.map { ProfilesCopy.copied($0.name) } ?? ProfilesCopy.createdNotSeen
        case .rename(let id, _, let name):
            return ProfilesCopy.renamed(read.first { $0.profileID == id }?.name ?? name)
        case .delete: return ProfilesCopy.deleted
        case .activate(let id, _):
            let active = read.first(where: \.isActive)
            return ProfilesCopy.activated(active?.name ?? read.first { $0.profileID == id }?.name ?? "")
        case .segment(_, _, _, let operation, _, _):
            return operation == .delete ? ProfilesCopy.segmentDeleted : ProfilesCopy.segmentSaved
        case .bolusSettings: return ProfilesCopy.bolusSettingsSaved
        }
    }
}
