import Foundation

/// The phone's end of the link, without the radio: when to look for the Mac, when to give a connection up, and the
/// conversation over it. Inputs in, effects out; it holds all the state there is.
public struct PhoneEnd {
    public enum Input {
        case bluetooth(on: Bool)
        /// The paired Mac, or none.
        case peer(PairedPeer?)
        case beginPairing(PairingExchange)
        case acceptCode
        case endPairing
        /// The radio connected to a Mac advertising the service looked for.
        case connected
        /// The connection ended, or couldn't be made.
        case disconnected
        /// The Mac is in range and faBolus isn't running on it.
        case notThere
        /// Subscribed: chunks of up to `size` bytes can go both ways.
        case ready(size: Int)
        case received(Data)
        /// The write in progress ended.
        case wrote(ok: Bool)
        /// Send a message; `token` comes back when it has gone.
        case send(Data, token: Int)
        /// The link above has had no completion for too long: start over.
        case startOver
        case tick
    }

    public enum Effect: Equatable {
        /// Look for a Mac on this service, and connect to the one found. `known`: it may be the one last used.
        case look(UUID, known: Bool)
        case stopLooking
        case disconnect
        case write(Data)
        /// Feed `tick` in this many seconds.
        case wake(after: Double)
        case event(Event)
    }

    public enum Event: Equatable, Sendable {
        case available(Bool)
        case message(Data)
        case sent(token: Int, ok: Bool)
        case compare(code: String, peerName: String)
        case paired(PairedPeer)
        case pairingFailed(PeerLinkError?)
    }

    private enum Talk {
        case session(PeerSession)
        case pairing(PairingExchange)
    }

    /// The service a Mac advertises only while it is pairing.
    public static let pairingServiceID = UUID(uuidString: "B1E0C1D4-7B52-4C0E-8E39-6A1D2F5C9A47")!
    /// A connection not proved within this long of being made is given up.
    static let setupSeconds = 20.0
    /// Waits before looking again after a connection that came to nothing; the last repeats.
    static let retrySeconds = [2.0, 10, 30, 60]

    private var bluetoothOn = false
    private var peer: PairedPeer?
    private var pairing = PairingAsk.none
    private var looking = false
    private var connected = false
    private var chunkSize: Int?
    private var talk: Talk?
    /// The Mac's first chunk of this conversation hasn't come: what comes before it belongs to an earlier one.
    private var awaitingStart = false
    private var outbox = Outbox()
    /// Made, and waiting for our last word to reach the Mac before the pairing's connection ends.
    private var made: PairedPeer?
    private var setupDeadline: Double?
    private var retryAt: Double?
    private var failures = 0
    /// Look for the service alone, not for the Mac last used.
    private var onlyScan = false

    public init() {}

    /// The Mac is there and has proved it is the paired one.
    public var isAvailable: Bool {
        if case .session(let session) = talk { session.isAuthenticated } else { false }
    }

    private var service: UUID? { pairing.isUnderWay ? Self.pairingServiceID : peer?.serviceID }

    /// - Parameter now: seconds on a clock that counts sleep.
    public mutating func handle(_ input: Input, now: Double) -> [Effect] {
        var out: [Effect] = []
        let wasAvailable = isAvailable
        catchUp(now, &out)
        switch input {
        case .bluetooth(let on):
            bluetoothOn = on
            looking = false
            if !on {
                if made != nil {
                    conclude(&out)
                } else if pairing.hasBegun {
                    failPairing(nil, &out)
                } else {
                    lose(&out)
                }
            }
            retryAt = nil
        case .peer(let next):
            guard next != peer else { break }
            peer = next
            if !pairing.isUnderWay { startOver(&out) }
        case .beginPairing(let exchange):
            pairing = .waiting(exchange)
            made = nil
            startOver(&out)
        case .endPairing:
            // One already made is finished, not undone: the Mac may have it too.
            guard pairing.isUnderWay, made == nil else { break }
            pairing = .none
            startOver(&out)
        case .acceptCode:
            guard case .pairing(var exchange) = talk else { break }
            do { try run(&exchange, { try $0.accept() }, &out) } catch { failPairing(error, &out) }
        case .connected:
            looking = false
            connected = true
            setupDeadline = now + Self.setupSeconds
        case .disconnected:
            // A connect that failed counts as a failure too, or one that fails at once would be asked for without end.
            // The end of a connection already given up says nothing about what came after it.
            guard connected else {
                if looking { failed(now) }
                looking = false
                break
            }
            looking = false
            // One that never got as far as the Mac proving itself counts as a failure; a good one that ended, no.
            if !wasAvailable { failed(now) }
            lose(&out)
            if made != nil { conclude(&out) } else if pairing.isUnderWay { failPairing(nil, &out) }
        case .notThere:
            guard connected else { break }
            lose(&out)
            // Straight back to looking for its service, which wakes a suspended app when the Mac app opens. No timer
            // would: they don't run while the app is suspended. Not to the Mac itself, which answers at once.
            if pairing.isUnderWay { failPairing(nil, &out) } else { onlyScan = true }
        case .ready(let size):
            guard connected else { break }
            chunkSize = size
            begin(&out)
        case .received(let chunk): receive(chunk, now, &out)
        case .wrote(let ok):
            if let token = outbox.finished() { out.append(.event(.sent(token: token, ok: ok))) }
            if !ok { drop(now, &out) } else if made != nil, outbox.isIdle { conclude(&out) }
        case .send(let message, let token):
            guard case .session(var session) = talk, let bytes = try? session.seal(message), let chunkSize else {
                out.append(.event(.sent(token: token, ok: false)))
                break
            }
            talk = .session(session)
            outbox.add(Chunk.split(bytes, size: chunkSize, starting: false), token: token)
        case .startOver: startOver(&out)
        case .tick: break
        }
        proceed(now, &out)
        if isAvailable != wasAvailable {
            if isAvailable {
                failures = 0
                setupDeadline = nil
            }
            out.append(.event(.available(isAvailable)))
        }
        if let wake = [setupDeadline, retryAt].compactMap({ $0 }).min() { out.append(.wake(after: max(0, wake - now))) }
        return out
    }

    // MARK: The connection

    /// Deadlines that passed while nothing ran: timers don't fire while the app is suspended.
    private mutating func catchUp(_ now: Double, _ out: inout [Effect]) {
        if let deadline = setupDeadline, now >= deadline, connected, !isAvailable, !pairing.isUnderWay {
            drop(now, &out)
        }
        if let at = retryAt, now >= at { retryAt = nil }
    }

    /// Looks for the Mac when it should and isn't, and hands the radio the next chunk.
    private mutating func proceed(_ now: Double, _ out: inout [Effect]) {
        if bluetoothOn, !connected, !looking, retryAt == nil, let service {
            looking = true
            out.append(.look(service, known: !pairing.isUnderWay && !onlyScan))
            onlyScan = false
        } else if looking, service == nil {
            looking = false
            out.append(.stopLooking)
        }
        if connected, let next = outbox.take() { out.append(.write(next)) }
    }

    /// What was said over the connection is over: its keys, and everything that hadn't gone.
    private mutating func lose(_ out: inout [Effect]) {
        connected = false
        chunkSize = nil
        talk = nil
        setupDeadline = nil
        for token in outbox.clear(connectionGone: true) { out.append(.event(.sent(token: token, ok: false))) }
    }

    private mutating func failed(_ now: Double) {
        retryAt = now + Self.retrySeconds[min(failures, Self.retrySeconds.count - 1)]
        failures += 1
    }

    /// Gives this connection up and looks again after a wait.
    private mutating func drop(_ now: Double, _ out: inout [Effect]) {
        guard connected else { return }
        // A pairing is never taken up again over another connection.
        if made != nil { return conclude(&out) }
        if pairing.isUnderWay { return failPairing(nil, &out) }
        failed(now)
        lose(&out)
        out.append(.disconnect)
    }

    /// Lets go of whatever there is and looks afresh, at once.
    private mutating func startOver(_ out: inout [Effect]) {
        if connected { out.append(.disconnect) } else if looking { out.append(.stopLooking) }
        looking = false
        lose(&out)
        failures = 0
        retryAt = nil
    }

    // MARK: The conversation

    private mutating func begin(_ out: inout [Effect]) {
        guard let chunkSize else { return }
        if pairing.hasBegun { return failPairing(nil, &out) }
        for token in outbox.clear(connectionGone: false) { out.append(.event(.sent(token: token, ok: false))) }
        awaitingStart = true
        let opening: Data?
        if let exchange = pairing.begin() {
            talk = .pairing(exchange)
            opening = exchange.opening
        } else if let peer {
            let session = PeerSession(peer)
            talk = .session(session)
            opening = session.opening
        } else {
            return
        }
        if let opening { outbox.add(Chunk.split(opening, size: chunkSize, starting: true)) }
    }

    private mutating func receive(_ chunk: Data, _ now: Double, _ out: inout [Effect]) {
        guard let talk, let (starting, bytes) = Chunk.read(chunk) else { return }
        if awaitingStart {
            guard starting else { return }
            awaitingStart = false
        } else if starting {
            // The Mac began again under us: our keys are for a conversation it no longer has.
            return drop(now, &out)
        }
        switch talk {
        case .session(var session):
            do {
                let events = try session.receive(bytes)
                self.talk = .session(session)
                for event in events {
                    switch event {
                    case .send(let next): say(next, &out)
                    case .authenticated: break
                    case .message(let message): out.append(.event(.message(message)))
                    case .resetAsked: return drop(now, &out)
                    }
                }
            } catch { drop(now, &out) }
        case .pairing(var exchange):
            do { try run(&exchange, { try $0.receive(bytes) }, &out) } catch { failPairing(error, &out) }
        }
    }

    private mutating func say(_ bytes: Data, _ out: inout [Effect]) {
        guard let chunkSize else { return }
        outbox.add(Chunk.split(bytes, size: chunkSize, starting: false))
    }

    private mutating func run(
        _ exchange: inout PairingExchange, _ step: (inout PairingExchange) throws -> [PairingExchange.Event],
        _ out: inout [Effect]
    ) throws {
        let events = try step(&exchange)
        talk = .pairing(exchange)
        for event in events {
            switch event {
            case .send(let next): say(next, &out)
            case .compare(let code, let name): out.append(.event(.compare(code: code, peerName: name)))
            case .paired(let peer): made = peer
            }
        }
        if made != nil, outbox.isIdle { conclude(&out) }
    }

    /// The pair is made and the Mac has our word: from now on the phone looks for it as its own.
    private mutating func conclude(_ out: inout [Effect]) {
        guard let peer = made else { return }
        made = nil
        pairing = .none
        self.peer = peer
        startOver(&out)
        out.append(.event(.paired(peer)))
    }

    /// One try for each time the user asked: a failed pairing is never tried again by itself.
    private mutating func failPairing(_ error: (any Error)?, _ out: inout [Effect]) {
        guard pairing.isUnderWay, made == nil else { return }
        pairing = .none
        startOver(&out)
        out.append(.event(.pairingFailed(error as? PeerLinkError)))
    }
}
