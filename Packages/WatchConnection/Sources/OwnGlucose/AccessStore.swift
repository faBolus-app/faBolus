import Connectivity
import Foundation
import faBolusCore

/// What this watch may read of Dexcom's, in its Keychain with the sign-in the iPhone lent it.
public struct AccessStore: Sendable {
    public static let keychainService = "com.fabolus.watch.dexcomshare"
    private static let item = "login"
    private let secrets: any SecretStore

    public init(secrets: any SecretStore = KeychainSecretStore(service: AccessStore.keychainService)) {
        self.secrets = secrets
    }

    public var access: DexcomAccess? {
        secrets.secret(for: Self.item).flatMap {
            try? JSONDecoder().decode(DexcomAccess.self, from: Data($0.utf8))
        }
    }

    /// Forgets everything: the Keychain can outlast the app, and this is another install of it.
    func clear() { try? secrets.setSecret(nil, for: Self.item) }

    /// Keeps `access` whatever its revision.
    func replace(_ access: DexcomAccess) {
        guard let data = try? JSONEncoder().encode(access), let text = String(data: data, encoding: .utf8) else {
            return
        }
        try? secrets.setSecret(text, for: Self.item)
    }

    /// Takes a later one. One without the account is kept too, so that one sent before it can't bring it back.
    /// - Returns: whether anything changed.
    func take(_ access: DexcomAccess) -> Bool {
        if let held = self.access, held.revision >= access.revision { return false }
        guard let data = try? JSONEncoder().encode(access), let text = String(data: data, encoding: .utf8) else {
            return false
        }
        do {
            try secrets.setSecret(text, for: Self.item)
        } catch {
            // One that ends it must not leave the old account behind.
            if access.account == nil { try? secrets.setSecret(nil, for: Self.item) }
        }
        return true
    }
}
