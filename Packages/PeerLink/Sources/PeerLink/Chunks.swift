import Foundation

/// One write or notification. Its first byte says whether it starts a new conversation: either side can lose its
/// keys while the radio's connection stays up (iOS ended the app, the Mac app was opened again), and what follows
/// must never be read as the rest of the old one.
enum Chunk {
    private static let starts: UInt8 = 1
    private static let continues: UInt8 = 0

    /// `bytes` in chunks of at most `size`, the first marked when it starts a conversation.
    static func split(_ bytes: Data, size: Int, starting: Bool) -> [Data] {
        bytes.pieces(of: max(1, size - 1)).enumerated().map { index, piece in
            Data([starting && index == 0 ? starts : continues]) + piece
        }
    }

    static func read(_ chunk: Data) -> (starting: Bool, bytes: Data)? {
        guard let first = chunk.first, first == starts || first == continues else { return nil }
        return (first == starts, Data(chunk.dropFirst()))
    }
}

/// Chunks waiting for the radio, which takes one at a time, each message with a token to say when it has gone.
struct Outbox {
    private var waiting: [(chunk: Data, last: Int?)] = []
    /// A chunk is with the radio. Kept apart from those waiting, so what the radio says about it is never taken for
    /// one added since.
    private var busy = false
    private var busyToken: Int?

    var isIdle: Bool { waiting.isEmpty && !busy }

    mutating func add(_ chunks: [Data], token: Int? = nil) {
        for (index, chunk) in chunks.enumerated() { waiting.append((chunk, index == chunks.count - 1 ? token : nil)) }
    }

    /// The next chunk to hand over, when the radio is free.
    mutating func take() -> Data? {
        guard !busy, !waiting.isEmpty else { return nil }
        let next = waiting.removeFirst()
        busy = true
        busyToken = next.last
        return next.chunk
    }

    /// The radio is done with the chunk it had. The token of the message it completed.
    mutating func finished() -> Int? {
        defer {
            busy = false
            busyToken = nil
        }
        return busyToken
    }

    /// Nothing waiting is wanted any more. The tokens of the messages that didn't all go. The radio may still have
    /// its chunk, unless its connection has gone too.
    mutating func clear(connectionGone: Bool) -> [Int] {
        let tokens = [busyToken].compactMap { $0 } + waiting.compactMap(\.last)
        waiting = []
        busyToken = nil
        if connectionGone { busy = false }
        return tokens
    }
}
