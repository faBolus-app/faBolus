import Foundation

/// Any JSON value, for a backup's settings and for checking that a file was read whole.
public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .number(let value):
            if let whole = Int(exactly: value) { try c.encode(whole) } else { try c.encode(value) }
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }

    /// `value` as JSON.
    init(_ value: some Encodable) throws {
        // In an array: a value on its own (a number, a null) is no JSON document.
        self = try JSONDecoder().decode([JSONValue].self, from: BackupFile.encoder.encode([value]))[0]
    }

    /// This as a `Value`, only when nothing of it was lost on the way: the app's own types fall back to a default for a
    /// field they can't read, which is right for its saved settings and wrong for a file the user is told was restored.
    func whole<Value: Codable>(_ type: Value.Type = Value.self) throws -> Value {
        let value = try BackupFile.decoder.decode([Value].self, from: BackupFile.encoder.encode([self]))[0]
        guard isKept(in: try JSONValue(value)) else { throw BackupFile.Problem.unreadable }
        return value
    }

    /// Everything here is in `other` too, which may have more: a setting this file is too old to know.
    func isKept(in other: JSONValue) -> Bool {
        switch (self, other) {
        case (.object(let mine), .object(let theirs)):
            return mine.allSatisfy { key, value in theirs[key].map(value.isKept(in:)) ?? (value == .null) }
        case (.array(let mine), .array(let theirs)):
            return mine.count == theirs.count && zip(mine, theirs).allSatisfy { $0.isKept(in: $1) }
        default: return self == other
        }
    }
}
