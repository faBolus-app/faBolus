import Foundation

/// What of Dexcom's the watch may read by itself, for when no iPhone is near: the Share sign-in the iPhone lends it, and the
/// sensor.
public struct DexcomAccess: Codable, Sendable, Hashable {
    public struct Account: Codable, Sendable, Hashable {
        public var username: String
        public var password: String
        /// The Share server's address, one of `KnownShareServers`.
        public var server: String

        public init(username: String, password: String, server: String) {
            self.username = username
            self.password = password
            self.server = server
        }
    }

    /// Later ones win, in whatever order they arrive.
    public var revision: Int
    /// For Dexcom Share; `nil` when the watch may no longer keep one.
    public var account: Account?
    /// The revision `account` was last lent or saved in: a sign-in Dexcom refused is tried again only once this has moved.
    public var accountRevision: Int
    /// Over Bluetooth, alongside Dexcom's own watch app.
    public var readsSensor: Bool

    /// - Parameter accountRevision: `revision` when not given.
    public init(revision: Int, account: Account?, readsSensor: Bool = false, accountRevision: Int? = nil) {
        self.revision = revision
        self.account = account
        self.accountRevision = accountRevision ?? revision
        self.readsSensor = readsSensor
    }
}
