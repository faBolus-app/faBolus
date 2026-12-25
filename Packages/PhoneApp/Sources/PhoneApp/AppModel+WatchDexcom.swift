import Foundation
import GlucoseSources
import faBolusCore

/// Whether the Apple Watch may read glucose from Dexcom Share by itself, with this phone's sign-in.
public struct AppleWatchDexcom: Codable, Sendable, Equatable {
    public var isOn = false
    /// Counts what the watch was to be told, so it keeps the last whatever order it hears them in; 0 before there was any.
    public var revision = 0

    public init() {}
}

extension AppModel {
    /// Turning it on needs a saved Dexcom Share account.
    public var canLendDexcomToWatch: Bool { environment.glucoseSources.account.credentials != nil }

    public func setAppleWatchDexcom(_ isOn: Bool) {
        guard isOn != settings.appleWatchDexcom.isOn, !isOn || canLendDexcomToWatch else { return }
        var next = settings.appleWatchDexcom
        next.isOn = isOn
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
        settings.appleWatchDexcom.revision = nextDexcomRevision
    }

    /// Past any given before, by an earlier install of this app too: the watch's app may have kept that one's.
    private var nextDexcomRevision: Int {
        max(settings.appleWatchDexcom.revision + 1, Int(now.timeIntervalSince1970))
    }
}
