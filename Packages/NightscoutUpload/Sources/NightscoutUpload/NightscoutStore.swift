import Foundation
import faBolusCore

/// The connected site, as saved between launches. Its token is in the Keychain.
public struct NightscoutConnection: Codable, Hashable, Sendable {
    public let site: NightscoutSite
    public var version: String
    /// `nil` when it couldn't be told.
    public var openToAnyone: Bool?
    /// `SiteStatus.snoozesAlarms`, when the site was last asked.
    public var snoozesAlarms: Bool?
    /// `SiteStatus.showsSensor`, when the site was last asked.
    public var showsSensor: Bool?
    public var connectedAt: Date
    /// The site refused the token. Nothing more is sent until the user saves one again: Nightscout slows every request
    /// from an address that keeps failing.
    public var refused = false

    public init(site: NightscoutSite, check: SiteCheck, connectedAt: Date) {
        self.site = site
        version = check.version
        openToAnyone = check.openToAnyone
        snoozesAlarms = check.snoozesAlarms
        showsSensor = check.showsSensor
        self.connectedAt = connectedAt
    }
}

/// A read of the pump's other settings and profiles, for the upload alone: it is done again a day later, and sooner for
/// another pump or once another profile is active.
public struct SettingsRead: Codable, Hashable, Sendable {
    public var pump: UInt32
    public var activeProfile: Int
    public var at: Date

    public init(pump: UInt32, activeProfile: Int, at: Date) {
        self.pump = pump
        self.activeProfile = activeProfile
        self.at = at
    }

    public static let interval: TimeInterval = 86_400

    /// Whether this read still does for `pump` with `activeProfile`. One from after `now` was noted before the phone's
    /// clock was set back.
    public func isEnough(pump: UInt32, activeProfile: Int, now: Date) -> Bool {
        pump == self.pump && activeProfile == self.activeProfile && at <= now
            && now.timeIntervalSince(at) < Self.interval
    }
}

/// A fill the user asked for, which goes on across launches.
public struct FillRequest: Codable, Hashable, Sendable {
    /// Nothing from before this is sent.
    public let from: Date
    /// The user saw what it would send and said yes.
    public var isConfirmed = false
    /// The records the site accepted for it.
    public var sent = 0

    public init(from: Date) { self.from = from }
}

/// Where the connection is kept: the site and the choices in the app's defaults, the token and the key records are
/// named under in the Keychain.
public struct NightscoutStore: @unchecked Sendable {
    // @unchecked Sendable: UserDefaults is thread-safe; it just isn't annotated on every SDK this builds with.
    public static let keychainService = "com.fabolus.app.nightscout"

    public struct Saved: Sendable {
        public var connection: NightscoutConnection
        public var token: NightscoutToken
        public var identity: RecordIdentity
        public var choices: UploadChoices
    }

    private let defaults: UserDefaults
    private let secrets: any SecretStore

    private enum Key: String {
        case connection = "nightscout.connection", choices = "nightscout.choices"
        case settingsRead = "nightscout.settingsRead", fill = "nightscout.fill"
    }
    private enum Secret: String { case token = "accessToken", identity = "identityKey" }

    public init(defaults: UserDefaults, secrets: any SecretStore = KeychainSecretStore(service: Self.keychainService)) {
        self.defaults = defaults
        self.secrets = secrets
    }

    /// The saved connection, or `nil` when any part of it is missing. The choices alone must not count: on a new phone
    /// restored from a backup the Keychain's items are gone, and records already sent would go again under new names.
    public func load() -> Saved? {
        guard let connection: NightscoutConnection = value(.connection),
            let token = secrets.secret(for: Secret.token.rawValue).flatMap(NightscoutToken.init),
            let identity = identityKey().flatMap(RecordIdentity.init(key:))
        else { return nil }
        return Saved(
            connection: connection, token: token, identity: identity, choices: value(.choices) ?? UploadChoices())
    }

    /// Saves a site just checked. The switches stay as they are only for the site already connected; another starts
    /// with everything off. The secrets are written first, so a connection saved always has them.
    public func connect(_ connection: NightscoutConnection, token: NightscoutToken) throws -> Saved {
        let held = load()
        let choices = held?.connection.site == connection.site ? held?.choices ?? UploadChoices() : UploadChoices()
        let key = identityKey() ?? RecordIdentity.newKey()
        guard let identity = RecordIdentity(key: key) else { throw CocoaError(.coderInvalidValue) }
        try secrets.setSecret(key.base64EncodedString(), for: Secret.identity.rawValue)
        try secrets.setSecret(token.value, for: Secret.token.rawValue)
        save(choices)
        save(connection)
        return Saved(connection: connection, token: token, identity: identity, choices: choices)
    }

    public func save(_ connection: NightscoutConnection) { set(connection, .connection) }
    public func save(_ choices: UploadChoices) { set(choices, .choices) }

    /// When the settings no routine read brings were last read for the upload; `nil` for never.
    public var settingsRead: SettingsRead? { value(.settingsRead) }
    public func save(_ read: SettingsRead?) {
        if let read { set(read, .settingsRead) } else { defaults.removeObject(forKey: Key.settingsRead.rawValue) }
    }

    /// The fill under way; `nil` for none.
    public var fill: FillRequest? { value(.fill) }
    public func save(_ fill: FillRequest?) {
        if let fill { set(fill, .fill) } else { defaults.removeObject(forKey: Key.fill.rawValue) }
    }

    /// Forgets the site, its token and the choices. The key stays: with it, records sent again to the same site
    /// replace themselves.
    public func disconnect() throws {
        defaults.removeObject(forKey: Key.connection.rawValue)
        defaults.removeObject(forKey: Key.choices.rawValue)
        save(nil as SettingsRead?)
        save(nil as FillRequest?)
        try secrets.setSecret(nil, for: Secret.token.rawValue)
    }

    private func identityKey() -> Data? {
        secrets.secret(for: Secret.identity.rawValue).flatMap { Data(base64Encoded: $0) }
            .flatMap { $0.count == RecordIdentity.keyLength ? $0 : nil }
    }

    private func value<Value: Decodable>(_ key: Key) -> Value? {
        defaults.data(forKey: key.rawValue).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func set(_ value: some Encodable, _ key: Key) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key.rawValue)
    }
}
