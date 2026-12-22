import Foundation

/// What a frame holds. Everything but `sealed` is sent before the two sides have proved who they are, and is
/// treated as coming from anyone.
enum FrameKind: UInt8 {
    /// Opens a session: the link's version and a key made for this connection.
    case hello = 1
    /// The sender's half of the session's keys.
    case key = 2
    /// An encrypted message.
    case sealed = 3
    /// The sender has no session with the other side: start again.
    case reset = 4
    /// Pairing, in order.
    case pairHello = 16
    case pairCommit = 17
    case pairNonce = 18
    case pairConfirm = 19
}

struct Frame: Equatable {
    var kind: FrameKind
    var body: Data

    /// On the wire: the body's length (4 bytes, big-endian), the kind, the body.
    var encoded: Data {
        var out = Data()
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(kind.rawValue)
        out.append(body)
        return out
    }
}

public enum PeerLinkError: Error, Equatable {
    /// The other side sent something this link never sends, or too much of it.
    case malformed
    /// It speaks another version of the link.
    case otherVersion
    /// It isn't the paired device, or a message was altered, repeated or lost on the way.
    case notAuthentic
    /// Not at a step where this can happen.
    case outOfOrder
}

/// Puts the frames of one direction of one connection back together from the pieces a radio delivers in order.
struct FrameReader {
    /// Far above any message of the protocol (a chart is about 5 KB), so nothing unauthenticated can make this
    /// side hold much.
    static let maxBody = 64 * 1024
    static let headerLength = 5
    private var buffer = Data()

    mutating func append(_ bytes: Data) throws -> [Frame] {
        buffer.append(bytes)
        var frames: [Frame] = []
        while buffer.count >= Self.headerLength {
            let length = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard length <= Self.maxBody, let kind = FrameKind(rawValue: buffer[buffer.startIndex + 4]) else {
                throw PeerLinkError.malformed
            }
            guard buffer.count >= Self.headerLength + length else { break }
            // Copied, so each frame's indices start at zero.
            frames.append(Frame(kind: kind, body: Data(buffer.dropFirst(Self.headerLength).prefix(length))))
            buffer = Data(buffer.dropFirst(Self.headerLength + length))
        }
        return frames
    }
}

extension Data {
    /// In pieces of at most `size` bytes, for a radio's writes.
    public func pieces(of size: Int) -> [Data] {
        guard size > 0 else { return [] }
        return stride(from: 0, to: count, by: size).map {
            Data(self[index(startIndex, offsetBy: $0)..<index(startIndex, offsetBy: Swift.min($0 + size, count))])
        }
    }
}
