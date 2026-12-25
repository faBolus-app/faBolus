import Connectivity
import Foundation
import faBolusCore

/// The sign-in the iPhone lent this watch, in its Keychain.
public struct LoginStore: Sendable {
    public static let keychainService = "com.fabolus.watch.dexcomshare"
    private static let item = "login"
    private let secrets: any SecretStore

    public init(secrets: any SecretStore = KeychainSecretStore(service: LoginStore.keychainService)) {
        self.secrets = secrets
    }

    public var login: GlucoseLogin? {
        secrets.secret(for: Self.item).flatMap {
            try? JSONDecoder().decode(GlucoseLogin.self, from: Data($0.utf8))
        }
    }

    /// Forgets everything: the Keychain can outlast the app, and this is another install of it.
    func clear() { try? secrets.setSecret(nil, for: Self.item) }

    /// Takes a later one. The end of it is kept too, without the account, so that one sent before it can't bring it back.
    /// - Returns: whether anything changed.
    func take(_ login: GlucoseLogin) -> Bool {
        if let held = self.login, held.revision >= login.revision { return false }
        guard let data = try? JSONEncoder().encode(login), let text = String(data: data, encoding: .utf8) else {
            return false
        }
        do {
            try secrets.setSecret(text, for: Self.item)
        } catch {
            // One that ends it must not leave the old account behind.
            if login.account == nil { try? secrets.setSecret(nil, for: Self.item) }
        }
        return true
    }
}
