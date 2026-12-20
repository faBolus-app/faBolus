import Foundation
import PumpSession
import Security

/// Whether the phone has been unlocked once since it started. Until then iOS can launch the app in the
/// background (Bluetooth restoration) while its settings, its files and its Keychain items can't be read:
/// settings read as empty and files as missing, so a launch built then would take a paired pump for none and
/// a first launch for a wipe. Nothing is built until this says yes. It is not "unlocked now": a launch while
/// the phone is locked, after its first unlock, reads everything and must run.
public struct FirstUnlock: Sendable {
    /// A file kept with the same protection as the app's data, readable only after the first unlock.
    public let probeURL: URL?
    /// The Keychain says its after-first-unlock items can't be read yet.
    let keychainLocked: @Sendable () -> Bool

    public static let probeName = "first-unlock-probe"

    public init(directory: URL?, keychainLocked: @escaping @Sendable () -> Bool = FirstUnlock.pairingItemLocked) {
        probeURL = directory?.appendingPathComponent(Self.probeName)
        self.keychainLocked = keychainLocked
    }

    /// True once the app's data can be read. Both must agree: the probe file reads (or, missing, is written
    /// and reads back), and the Keychain doesn't refuse the pump pairing's item as not yet unlocked.
    public func hasHappened() -> Bool {
        if keychainLocked() { return false }
        // No App Group folder: nothing to judge from, so only an active app (`repair`) builds.
        guard let probeURL else { return false }
        if (try? Data(contentsOf: probeURL)) != nil { return true }
        // Missing, or unreadable: write it, then it must read back. Writing a file of this protection fails
        // before the first unlock, and a read of an existing one fails there too.
        guard !FileManager.default.fileExists(atPath: probeURL.path) else { return false }
        do {
            try Data([1]).write(to: probeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            return false
        }
        return (try? Data(contentsOf: probeURL)) != nil
    }

    /// Writes the probe again, from an app the user has open (which proves the first unlock): a probe that
    /// can't be read for another reason would otherwise hold every later background launch.
    public func repair() {
        guard let probeURL, (try? Data(contentsOf: probeURL)) == nil else { return }
        try? FileManager.default.removeItem(at: probeURL)
        try? Data([1]).write(to: probeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The Keychain refuses the pump pairing's item with "interaction not allowed", as it does for an
    /// after-first-unlock item before the first unlock. No item at all says nothing either way.
    public static func pairingItemLocked() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: PairingSecrets.keychainService,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true
        ]
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecInteractionNotAllowed
    }
}
