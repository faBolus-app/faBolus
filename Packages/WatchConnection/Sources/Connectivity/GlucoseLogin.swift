import Foundation

/// The Dexcom Share sign-in the iPhone lends the watch, so it can read glucose with no iPhone near; or its end.
public struct GlucoseLogin: Codable, Sendable, Hashable {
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
    /// `nil` when the watch may no longer keep one.
    public var account: Account?

    public init(revision: Int, account: Account?) {
        self.revision = revision
        self.account = account
    }
}
