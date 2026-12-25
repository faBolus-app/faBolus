import Foundation
import GlucoseSources
import faBolusCore

/// What the Apple Watch may read of Dexcom's by itself.
public struct AppleWatchDexcom: Codable, Sendable, Equatable {
    /// Dexcom Share, with this phone's sign-in.
    public var isOn = false
    /// A G7 or ONE+, alongside Dexcom's watch app.
    public var readsSensor = false
    /// Counts what the watch was to be told, so it keeps the last whatever order it hears them in; 0 before there was any.
    public var revision = 0
    /// The `revision` in which the account was last lent, or saved again.
    public var accountRevision = 0

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isOn = try values.decodeIfPresent(Bool.self, forKey: .isOn) ?? false
        readsSensor = try values.decodeIfPresent(Bool.self, forKey: .readsSensor) ?? false
        revision = try values.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        accountRevision = try values.decodeIfPresent(Int.self, forKey: .accountRevision) ?? revision
    }
}

extension AppModel {
    /// Turning it on needs a saved Dexcom Share account.
    public var canLendDexcomToWatch: Bool { environment.glucoseSources.account.credentials != nil }

    public func setAppleWatchDexcom(_ isOn: Bool) {
        guard isOn != settings.appleWatchDexcom.isOn, !isOn || canLendDexcomToWatch else { return }
        var next = settings.appleWatchDexcom
        next.isOn = isOn
        next.revision = nextDexcomRevision
        next.accountRevision = next.revision
        settings.appleWatchDexcom = next
    }

    public func setAppleWatchReadsSensor(_ reads: Bool) {
        guard reads != settings.appleWatchDexcom.readsSensor else { return }
        var next = settings.appleWatchDexcom
        next.readsSensor = reads
        next.revision = nextDexcomRevision
        settings.appleWatchDexcom = next
    }

    /// The account the watch may keep now; `nil` when it may keep none.
    public var dexcomForWatch: ShareCredentials? {
        settings.appleWatchDexcom.isOn ? environment.glucoseSources.account.credentials : nil
    }

    /// The saved account changed or was removed: the watch is told, and a removed one is no longer lent.
    func dexcomAccountChanged() {
        guard settings.appleWatchDexcom.isOn else { return }
        guard canLendDexcomToWatch else { return setAppleWatchDexcom(false) }
        var next = settings.appleWatchDexcom
        next.revision = nextDexcomRevision
        next.accountRevision = next.revision
        settings.appleWatchDexcom = next
    }

    /// Past any given before, by an earlier install of this app too: the watch's app may have kept that one's.
    private var nextDexcomRevision: Int {
        max(settings.appleWatchDexcom.revision + 1, Int(now.timeIntervalSince1970))
    }
}
