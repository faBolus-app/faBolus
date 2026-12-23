import CFabolusLink
import Foundation

/// One end of the link, over the C core. It has no thread of its own: call it from one place at a time.
/// `Role.watch` is for the tests, which run both ends.
public final class LinkCore {
    public enum Role: Sendable { case phone, watch }

    public enum PairFailure: Sendable, Hashable {
        case wrongCode, timedOut, disconnected
        /// The watch isn't showing a code.
        case notOpen
        case notSaved
        case broken
    }

    public enum Event: Sendable, Hashable {
        case sessionUp, sessionDown
        /// The other end has taken the message sent last.
        case sent
        /// The message sent last wasn't confirmed. The other end may have it all the same.
        case notConfirmed
        case message(Data)
        case paired
        case pairFailed(PairFailure)
        /// The watch says it holds no key, or another one. A hint: nothing signs it.
        case watchNotPaired
        case watchOtherVersion
    }

    public enum LinkError: Error, Hashable {
        case noSession, busy, badLength, cannotPair, ciphersFailed, reentered
    }

    public static let maxMessage = Int(FBL_MAX_MESSAGE)

    /// Sends a frame; false when it can't go now.
    public var send: (Data) -> Bool = { _ in false }
    /// Saves a new pairing's key; the pairing fails when this returns false.
    public var saveKey: (Data) -> Bool = { _ in false }

    private let memory: UnsafeMutableRawPointer
    private let link: OpaquePointer
    private let box: Unmanaged<Box>
    private var events: [Event] = []

    /// What the C callbacks hold. It doesn't keep the core alive.
    private final class Box { weak var core: LinkCore? }

    public init(role: Role) {
        let size = fbl_size()
        memory = .allocate(byteCount: size, alignment: 16)
        let box = Unmanaged.passRetained(Box())
        self.box = box
        var io = fbl_io(
            ctx: box.toOpaque(),
            send: { ctx, frame, count in
                guard let core = LinkCore.core(ctx), let frame else { return false }
                return core.send(Data(bytes: frame, count: count))
            },
            deliver: { ctx, message, count in
                guard let core = LinkCore.core(ctx), let message else { return false }
                core.events.append(.message(Data(bytes: message, count: count)))
                return true
            },
            save_key: { ctx, key in
                guard let core = LinkCore.core(ctx), let key else { return false }
                return core.saveKey(Data(bytes: key, count: Int(FBL_KEY_LEN)))
            },
            event: { ctx, event, reason in
                guard let core = LinkCore.core(ctx), let event = Event(event, reason: reason) else { return }
                core.events.append(event)
            })
        var ciphers = LinkCiphers.table()
        link = fbl_init(memory, role == .phone ? FBL_PHONE : FBL_WATCH, &io, &ciphers)
        box.takeUnretainedValue().core = self
    }

    deinit {
        // Frees what a pairing in progress holds. The box answers nothing by now.
        fbl_cancel_pairing(link, 0)
        memset_s(memory, fbl_size(), 0, fbl_size())
        memory.deallocate()
        box.release()
    }

    private static func core(_ ctx: UnsafeMutableRawPointer?) -> LinkCore? {
        ctx.flatMap { Unmanaged<Box>.fromOpaque($0).takeUnretainedValue().core }
    }

    /// What has happened since the last call, in order.
    public func takeEvents() -> [Event] {
        defer { events = [] }
        return events
    }

    public var hasKey: Bool { fbl_has_key(link) }
    public var isUp: Bool { fbl_session_is_up(link) }
    public var isSending: Bool { fbl_is_sending(link) }
    public var isPairing: Bool { fbl_is_pairing(link) }

    /// When `tick` is next due, in the caller's milliseconds.
    public var deadline: UInt64? {
        let deadline = fbl_deadline(link)
        return deadline == UInt64.max ? nil : deadline
    }

    public func setKey(_ key: Data?, now: UInt64) {
        guard let key, key.count == Int(FBL_KEY_LEN) else {
            fbl_set_key(link, nil, now)
            return
        }
        _ = [UInt8](key).withUnsafeBufferPointer { fbl_set_key(link, $0.baseAddress, now) }
    }

    public func connected(maxFrame: Int, now: UInt64) { fbl_connected(link, max(0, maxFrame), now) }
    public func disconnected(now: UInt64) { fbl_disconnected(link, now) }
    public func ready(now: UInt64) { fbl_ready(link, now) }
    public func tick(now: UInt64) { fbl_tick(link, now) }

    public func receive(_ frame: Data, now: UInt64) {
        _ = [UInt8](frame).withUnsafeBufferPointer { fbl_receive(link, $0.baseAddress, $0.count, now) }
    }

    /// One message at a time: exactly one `.sent` or `.notConfirmed` follows.
    public func send(_ message: Data, now: UInt64) throws(LinkError) {
        try Self.check([UInt8](message).withUnsafeBufferPointer { fbl_send(link, $0.baseAddress, $0.count, now) })
    }

    public func pair(code: String, now: UInt64) throws(LinkError) {
        let digits = code.utf8.map { CChar(bitPattern: $0) }
        guard digits.count == Int(FBL_CODE_LEN) else { throw .cannotPair }
        try Self.check(digits.withUnsafeBufferPointer { fbl_pair(link, $0.baseAddress, now) })
    }

    public func cancelPairing(now: UInt64) { fbl_cancel_pairing(link, now) }

    private static func check(_ result: fbl_result) throws(LinkError) {
        switch result {
        case FBL_OK: return
        case FBL_NO_SESSION: throw .noSession
        case FBL_BUSY: throw .busy
        case FBL_BAD_LENGTH: throw .badLength
        case FBL_CANNOT_PAIR: throw .cannotPair
        case FBL_REENTERED: throw .reentered
        default: throw .ciphersFailed
        }
    }
}

extension LinkCore.Event {
    fileprivate init?(_ event: fbl_event, reason: Int32) {
        switch event {
        case FBL_EVENT_SESSION_UP: self = .sessionUp
        case FBL_EVENT_SESSION_DOWN: self = .sessionDown
        case FBL_EVENT_SENT: self = .sent
        case FBL_EVENT_NOT_CONFIRMED: self = .notConfirmed
        case FBL_EVENT_PAIRED: self = .paired
        case FBL_EVENT_WATCH_NOT_PAIRED: self = .watchNotPaired
        case FBL_EVENT_WATCH_OTHER_VERSION: self = .watchOtherVersion
        case FBL_EVENT_PAIR_FAILED:
            switch fbl_pair_failure(UInt32(reason)) {
            case FBL_PAIR_WRONG_CODE: self = .pairFailed(.wrongCode)
            case FBL_PAIR_TIMED_OUT: self = .pairFailed(.timedOut)
            case FBL_PAIR_DISCONNECTED: self = .pairFailed(.disconnected)
            case FBL_PAIR_NOT_OPEN: self = .pairFailed(.notOpen)
            case FBL_PAIR_NOT_SAVED: self = .pairFailed(.notSaved)
            default: self = .pairFailed(.broken)
            }
        default: return nil
        }
    }
}
