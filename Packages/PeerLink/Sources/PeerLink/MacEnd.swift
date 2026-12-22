import Foundation

/// The Mac's end of the link, without the radio. Anyone in range may connect to what a Mac advertises, so it talks
/// to several at once until one proves to be the paired phone; only that one's messages come through, and only it
/// is sent any.
public struct MacEnd {
    /// The radio's name for a connected device.
    public typealias Central = UUID

    public enum Input {
        case bluetooth(on: Bool)
        case peer(PairedPeer?)
        case beginPairing(PairingExchange)
        case acceptCode
        case endPairing
        case subscribed(Central, size: Int)
        case unsubscribed(Central)
        case received(Central, Data)
        case send(Data, token: Int)
        /// The radio took the chunk it was given.
        case sentChunk(Central)
        case tick
    }

    public enum Effect: Equatable {
        /// Advertise this service alone, or nothing.
        case advertise(UUID?)
        /// Give this chunk to the radio, and say `sentChunk` once it has taken it.
        case send(Data, to: Central)
        /// Feed `tick` in this many seconds.
        case wake(after: Double)
        case event(Event)
    }

    public typealias Event = PhoneEnd.Event

    private enum Talk {
        case session(PeerSession)
        case pairing(PairingExchange)
        case none
    }

    private struct Visitor {
        var size: Int
        var talk: Talk = .none
        var outbox = Outbox()
        /// The next chunk to it starts a conversation.
        var starting = true
        let arrival: Int
    }

    /// Strangers kept at once; one more pushes out the oldest, so they can't keep the phone out.
    static let maxStrangers = 4
    /// After pairing, how long the pairing's service stays up at most for this side's last word to arrive.
    static let lingerSeconds = 3.0

    private var bluetoothOn = false
    private var peer: PairedPeer?
    private var pairing = PairingAsk.none
    /// The one device being paired with: the first to begin.
    private var pairingWith: Central?
    /// The pair is made; its service stays up until then, or until the phone leaves.
    private var lingerUntil: Double?
    private var advertised: UUID?
    private var visitors: [Central: Visitor] = [:]
    private var phone: Central?
    private var arrivals = 0

    public init() {}

    public var isAvailable: Bool { phone != nil }

    /// - Parameter now: seconds on a clock that counts sleep.
    public mutating func handle(_ input: Input, now: Double) -> [Effect] {
        var out: [Effect] = []
        let wasAvailable = isAvailable
        if let until = lingerUntil, now >= until { endLinger(&out) }
        switch input {
        case .bluetooth(let on):
            bluetoothOn = on
            // The radio forgets what it advertised and who was there.
            advertised = nil
            lingerUntil = nil
            forgetEveryone(&out)
            // One still waiting for the iPhone goes on waiting: macOS may only be asking to allow Bluetooth.
            if pairing.hasBegun { failPairing(nil, &out) }
        case .peer(let next):
            guard next != peer else { break }
            peer = next
            if pairing.hasBegun { failPairing(nil, &out) } else if lingerUntil == nil { forgetEveryone(&out) }
        case .beginPairing(let exchange):
            pairing = .waiting(exchange)
            lingerUntil = nil
            forgetEveryone(&out)
        case .endPairing:
            guard pairing.isUnderWay else { break }
            pairing = .none
            forgetEveryone(&out)
        case .acceptCode:
            guard let id = pairingWith, case .pairing(var exchange)? = visitors[id]?.talk else { break }
            do { try run(&exchange, with: id, { try $0.accept() }, now, &out) } catch { failPairing(error, &out) }
        case .subscribed(let id, let size):
            if visitors[id] != nil { left(id, &out) }
            arrivals += 1
            visitors[id] = Visitor(size: size, arrival: arrivals)
            let strangers = visitors.filter { $0.key != phone }
            if strangers.count > Self.maxStrangers,
                let oldest = strangers.min(by: { $0.value.arrival < $1.value.arrival })?.key
            {
                left(oldest, &out)
            }
        case .unsubscribed(let id): left(id, &out)
        case .received(let id, let chunk): receive(chunk, from: id, now, &out)
        case .send(let message, let token):
            guard let phone, case .session(var session)? = visitors[phone]?.talk, let bytes = try? session.seal(message)
            else {
                out.append(.event(.sent(token: token, ok: false)))
                break
            }
            visitors[phone]?.talk = .session(session)
            say(bytes, to: phone, token: token)
        case .sentChunk(let id):
            if let token = visitors[id]?.outbox.finished() { out.append(.event(.sent(token: token, ok: true))) }
        case .tick: break
        }
        let service =
            !bluetoothOn ? nil : pairing.isUnderWay || lingerUntil != nil ? PhoneEnd.pairingServiceID : peer?.serviceID
        if service != advertised {
            advertised = service
            out.append(.advertise(service))
        }
        for id in visitors.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            if let next = visitors[id]?.outbox.take() { out.append(.send(next, to: id)) }
        }
        if isAvailable != wasAvailable { out.append(.event(.available(isAvailable))) }
        if let lingerUntil { out.append(.wake(after: max(0, lingerUntil - now))) }
        return out
    }

    // MARK: Who is there

    private mutating func forget(_ id: Central, _ out: inout [Effect]) {
        guard var visitor = visitors.removeValue(forKey: id) else { return }
        for token in visitor.outbox.clear(connectionGone: true) { out.append(.event(.sent(token: token, ok: false))) }
        if phone == id { phone = nil }
        if pairingWith == id { pairingWith = nil }
    }

    /// A device has gone, by itself or pushed out. Going ends its pairing: an exchange is never begun a second time,
    /// because by then the other side knows this side's secret number and could choose its own to fit the code.
    private mutating func left(_ id: Central, _ out: inout [Effect]) {
        let wasPairing = id == pairingWith
        forget(id, &out)
        guard wasPairing else { return }
        if lingerUntil != nil { endLinger(&out) } else { failPairing(nil, &out) }
    }

    private mutating func forgetEveryone(_ out: inout [Effect]) {
        for id in Array(visitors.keys) { forget(id, &out) }
    }

    /// The phone has our last word, or has had time to: from now on it is met on the pair's own service.
    private mutating func endLinger(_ out: inout [Effect]) {
        lingerUntil = nil
        forgetEveryone(&out)
    }

    // MARK: The conversations

    private mutating func receive(_ chunk: Data, from id: Central, _ now: Double, _ out: inout [Effect]) {
        guard visitors[id] != nil, let (starting, bytes) = Chunk.read(chunk) else { return }
        if starting { begin(with: id, &out) }
        switch visitors[id]?.talk {
        case .session(var session)?:
            do {
                let events = try session.receive(bytes)
                visitors[id]?.talk = .session(session)
                for event in events {
                    switch event {
                    case .send(let next): say(next, to: id)
                    case .authenticated: phone = id
                    case .message(let message): if phone == id { out.append(.event(.message(message))) }
                    // The phone starts again by itself.
                    case .resetAsked: break
                    }
                }
            } catch { refuse(id, &out) }
        case .pairing(var exchange)?:
            do { try run(&exchange, with: id, { try $0.receive(bytes) }, now, &out) } catch { failPairing(error, &out) }
        case Talk.none?, nil: refuse(id, &out)
        }
    }

    private mutating func begin(with id: Central, _ out: inout [Effect]) {
        if phone == id { phone = nil }
        for token in visitors[id]?.outbox.clear(connectionGone: false) ?? [] {
            out.append(.event(.sent(token: token, ok: false)))
        }
        visitors[id]?.starting = true
        if pairing.isUnderWay {
            // One device, and one try. The one being paired with beginning again ends it; another is told nothing.
            guard pairingWith != id else { return failPairing(nil, &out) }
            guard let exchange = pairing.begin() else {
                visitors[id]?.talk = Talk.none
                return
            }
            pairingWith = id
            visitors[id]?.talk = .pairing(exchange)
        } else if let peer {
            visitors[id]?.talk = .session(PeerSession(peer))
        }
    }

    /// Ends the conversation and says so, so a phone that still thinks there is one starts again.
    private mutating func refuse(_ id: Central, _ out: inout [Effect]) {
        for token in visitors[id]?.outbox.clear(connectionGone: false) ?? [] {
            out.append(.event(.sent(token: token, ok: false)))
        }
        visitors[id]?.talk = Talk.none
        if phone == id { phone = nil }
        guard !pairing.isUnderWay, lingerUntil == nil else { return }
        // Marked as a start, so a phone waiting for ours takes it too.
        visitors[id]?.starting = true
        say(PeerSession.reset, to: id)
    }

    private mutating func say(_ bytes: Data, to id: Central, token: Int? = nil) {
        guard let visitor = visitors[id] else { return }
        visitors[id]?.outbox.add(
            Chunk.split(bytes, size: visitor.size, starting: visitor.starting), token: token)
        visitors[id]?.starting = false
    }

    private mutating func run(
        _ exchange: inout PairingExchange, with id: Central,
        _ step: (inout PairingExchange) throws -> [PairingExchange.Event], _ now: Double, _ out: inout [Effect]
    ) throws {
        let events = try step(&exchange)
        visitors[id]?.talk = .pairing(exchange)
        for event in events {
            switch event {
            case .send(let next): say(next, to: id)
            case .compare(let code, let name): out.append(.event(.compare(code: code, peerName: name)))
            case .paired(let peer):
                pairing = .none
                self.peer = peer
                lingerUntil = now + Self.lingerSeconds
                out.append(.event(.paired(peer)))
            }
        }
    }

    private mutating func failPairing(_ error: (any Error)?, _ out: inout [Effect]) {
        guard pairing.isUnderWay else { return }
        pairing = .none
        forgetEveryone(&out)
        out.append(.event(.pairingFailed(error as? PeerLinkError)))
    }
}
