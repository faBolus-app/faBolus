import Foundation
import Security
import os

let appLog = Logger(subsystem: "com.fabolus.app", category: "app")

/// The new app's first launch over the old one. The bundle ID is the old app's, so the old app's
/// settings, App Group files and Keychain items are still there; nothing of them is migrated. On the first
/// launch, before anything is built, they are removed, and the launch says so, so the alert pipeline also
/// withdraws whatever the old app left scheduled.
///
/// The one file kept is this app's own ledger, should it somehow exist: the old app's is a different file
/// (`remote-bolus-ledger.json`), so one named `bolus-ledger.json` was written by this app, and an unknown
/// outcome in it must keep blocking (R2) rather than vanish in a wipe.
public struct FirstLaunchWipe {
    /// Set once the wipe has run. Kept in the standard defaults, after their old contents are removed.
    public static let doneKey = "fabolus.firstLaunchWipe.v2"
    /// This app's own mark in its App Group folder, written once the wipe has run or been found done. Settings
    /// that read as empty (a launch before the phone's first unlock) never make a launch with it a first one.
    public static let markerName = "fabolus-installed"
    public static let keptFiles: Set<String> = ["bolus-ledger.json", markerName, FirstUnlock.probeName]

    let standard: UserDefaults
    /// The standard defaults' domain (the bundle ID).
    let standardDomain: String?
    let appGroup: UserDefaults?
    let appGroupID: String?
    let appGroupDirectory: URL?
    /// Removes every Keychain item the app can reach.
    let clearKeychain: () -> Void

    public init(
        standard: UserDefaults = .standard, standardDomain: String? = Bundle.main.bundleIdentifier,
        appGroupID: String?, appGroupDirectory: URL?,
        clearKeychain: @escaping () -> Void = FirstLaunchWipe.clearAppKeychain
    ) {
        self.standard = standard
        self.standardDomain = standardDomain
        self.appGroupID = appGroupID
        self.appGroup = appGroupID.flatMap(UserDefaults.init(suiteName:))
        self.appGroupDirectory = appGroupDirectory
        self.clearKeychain = clearKeychain
    }

    private var markerURL: URL? { appGroupDirectory?.appendingPathComponent(Self.markerName) }

    /// This app's mark is there but the setting written with it reads as unset: the settings can't be read
    /// yet (before the phone's first unlock), so nothing may be built on them. Not a first launch either.
    public var settingsLookUnread: Bool {
        guard let markerURL, FileManager.default.fileExists(atPath: markerURL.path) else { return false }
        return !standard.bool(forKey: Self.doneKey)
    }

    /// A first launch: neither the setting nor this app's mark says the wipe has run.
    public var isNeeded: Bool {
        if standard.bool(forKey: Self.doneKey) { return false }
        if let markerURL, FileManager.default.fileExists(atPath: markerURL.path) { return false }
        return true
    }

    /// Runs the wipe when this is the first launch. Returns whether it ran.
    @discardableResult
    public func runIfNeeded() -> Bool {
        guard isNeeded else {
            writeMarker()
            // Built with the mark beside unset settings (an app the user has open, whose settings can be read):
            // the setting is written again, so a later launch reads them as set.
            if !standard.bool(forKey: Self.doneKey) { standard.set(true, forKey: Self.doneKey) }
            return false
        }
        if let standardDomain { standard.removePersistentDomain(forName: standardDomain) }
        if let appGroupID { appGroup?.removePersistentDomain(forName: appGroupID) }
        if let appGroupDirectory { removeFiles(in: appGroupDirectory) }
        clearKeychain()
        standard.set(true, forKey: Self.doneKey)
        writeMarker()
        appLog.notice("first launch: the earlier app's data was removed")
        return true
    }

    private func writeMarker() {
        guard let markerURL, !FileManager.default.fileExists(atPath: markerURL.path) else { return }
        do { try Data().write(to: markerURL, options: .atomic) } catch {
            appLog.error("first launch: the install mark wasn't written: \(error)")
        }
    }

    private func removeFiles(in directory: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for item in items where !Self.keptFiles.contains(item.lastPathComponent) {
            // The system's own folders in a group container (Library) hold the old app's caches and
            // preferences too; they are recreated as needed.
            do { try fm.removeItem(at: item) } catch {
                appLog.error("first launch: \(item.lastPathComponent, privacy: .public) not removed: \(error)")
            }
        }
    }

    /// Every password and key item in the app's Keychain, synchronizable or not: the old app's pump
    /// pairing, CGM credentials and remote passcodes, whatever service each used.
    public static func clearAppKeychain() {
        for cls in [kSecClassGenericPassword, kSecClassInternetPassword, kSecClassKey] {
            SecItemDelete(
                [kSecClass as String: cls, kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
                    as CFDictionary)
        }
    }
}
