import Foundation

/// A notice the OS posts at `fireDate` unless the app withdraws it first: for what the app would tell then, when
/// iOS may have suspended it by then and nothing in the app could run to tell it.
public struct ScheduledNotice: Sendable, Hashable, Codable {
    public var identifier: String
    public var title: String
    public var body: String
    public var fireDate: Date

    public init(identifier: String, title: String, body: String, fireDate: Date) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.fireDate = fireDate
    }
}
