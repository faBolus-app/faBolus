import Foundation
import faBolusCore

/// The lights' saved values: the settings, the paired bridge and the controller's held state in the app's
/// defaults, and the bridge's application key in the Keychain.
public struct HueStore: HueStatePersisting, @unchecked Sendable {
    public static let keychainService = "com.fabolus.app.hue"

    // @unchecked Sendable: UserDefaults is thread-safe; it just isn't annotated on every SDK this builds with.
    let defaults: UserDefaults
    let secrets: any SecretStore

    enum Key: String {
        case settings = "hue.settings"
        case bridge = "hue.bridge"
        case state = "hue.controllerState"
    }

    public init(defaults: UserDefaults, secrets: any SecretStore = KeychainSecretStore(service: Self.keychainService)) {
        self.defaults = defaults
        self.secrets = secrets
    }

    public func loadSettings() -> HueSettings { load(.settings) ?? HueSettings() }
    public func saveSettings(_ settings: HueSettings) { save(settings, .settings) }

    public func loadBridge() -> HueBridgeConfig? { load(.bridge) }

    /// The application key for the saved bridge, from the Keychain.
    public func loadKey() -> String? { secrets.secret(for: "applicationKey") }

    /// Saves the bridge and its key, or forgets both with `nil`. The key is written first: a bridge saved
    /// without its key would look paired and fail every call.
    public func saveBridge(_ bridge: HueBridgeConfig?, key: String?) throws {
        if let bridge, let key {
            try secrets.setSecret(key, for: "applicationKey")
            save(bridge, .bridge)
        } else {
            defaults.removeObject(forKey: Key.bridge.rawValue)
            try secrets.setSecret(nil, for: "applicationKey")
        }
    }

    public func loadState() -> HueControllerState? { load(.state) }
    public func saveState(_ state: HueControllerState) { save(state, .state) }

    private func load<T: Decodable>(_ key: Key) -> T? {
        guard let data = defaults.data(forKey: key.rawValue) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, _ key: Key) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key.rawValue)
    }
}
