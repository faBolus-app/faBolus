import CryptoKit
import Foundation
import Testing
import faBolusCore

@testable import PeerLink

private final class MemorySecrets: SecretStore, @unchecked Sendable {
    // @unchecked Sendable: guarded by `lock`.
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func secret(for account: String) -> String? { lock.withLock { values[account] } }
    func setSecret(_ value: String?, for account: String) throws { lock.withLock { values[account] = value } }
}

/// Runs two exchanges against each other until neither has anything more to say.
private struct PairingRun {
    var phone = PairingExchange(role: .phone, name: "Phone")
    var mac = PairingExchange(role: .mac, name: "Mac")
    var phoneEvents: [PairingExchange.Event] = []
    var macEvents: [PairingExchange.Event] = []

    init() {}

    mutating func start() throws { try toMac(try #require(phone.opening)) }

    mutating func toMac(_ bytes: Data) throws {
        for event in try mac.receive(bytes) {
            macEvents.append(event)
            if case .send(let next) = event { try toPhone(next) }
        }
    }

    mutating func toPhone(_ bytes: Data) throws {
        for event in try phone.receive(bytes) {
            phoneEvents.append(event)
            if case .send(let next) = event { try toMac(next) }
        }
    }

    mutating func acceptOnPhone() throws {
        for event in try phone.accept() {
            phoneEvents.append(event)
            if case .send(let next) = event { try toMac(next) }
        }
    }

    mutating func acceptOnMac() throws {
        for event in try mac.accept() {
            macEvents.append(event)
            if case .send(let next) = event { try toPhone(next) }
        }
    }

    static func code(_ events: [PairingExchange.Event]) -> String? {
        events.compactMap { if case .compare(let code, _) = $0 { code } else { nil } }.first
    }
    static func pair(_ events: [PairingExchange.Event]) -> PairedPeer? {
        events.compactMap { if case .paired(let peer) = $0 { peer } else { nil } }.first
    }
}

func paired() throws -> (phone: PairedPeer, mac: PairedPeer) {
    var run = PairingRun()
    try run.start()
    try run.acceptOnPhone()
    try run.acceptOnMac()
    return (try #require(PairingRun.pair(run.phoneEvents)), try #require(PairingRun.pair(run.macEvents)))
}

@Suite struct PairingTests {
    @Test func bothShowOneCodeAndEndWithEachOthersKeys() throws {
        var run = PairingRun()
        try run.start()
        let code = try #require(PairingRun.code(run.phoneEvents))
        #expect(code == PairingRun.code(run.macEvents) && code.count == 6)
        #expect(run.phoneEvents.contains(.compare(code: code, peerName: "Mac")))
        try run.acceptOnMac()
        #expect(PairingRun.pair(run.macEvents) == nil, "the phone's user hasn't answered")
        #expect(PairingRun.pair(run.phoneEvents) == nil)
        try run.acceptOnPhone()
        let phone = try #require(PairingRun.pair(run.phoneEvents))
        let mac = try #require(PairingRun.pair(run.macEvents))
        #expect(phone.sharedSecret == mac.sharedSecret && phone.privateKey != mac.privateKey)
        #expect(phone.serviceID == mac.serviceID)
        #expect(phone.peerName == "Mac" && mac.peerName == "Phone")
    }

    @Test func everyPairIsAnother() throws {
        let (a, b) = (try paired(), try paired())
        #expect(a.phone.serviceID != b.phone.serviceID && a.phone.sharedSecret != b.phone.sharedSecret)
    }

    /// Someone in between runs one exchange with each side. The two sides then show different codes, and one
    /// side's yes means nothing to the other.
    @Test func someoneInBetweenShowsAsDifferentCodes() throws {
        for _ in 0..<20 {
            var toPhone = PairingRun()
            var toMac = PairingRun()
            try toPhone.start()
            try toMac.start()
            let onPhone = try #require(PairingRun.code(toPhone.phoneEvents))
            let onMac = try #require(PairingRun.code(toMac.macEvents))
            #expect(onPhone != onMac, "one chance in a million a try")
            guard case .send(let yes)? = try toPhone.phone.accept().first else { return }
            #expect(throws: PeerLinkError.notAuthentic) { try toMac.mac.receive(yes) }
        }
    }

    /// The Mac's side changes its number after seeing the phone's, to steer the code.
    @Test func aNumberChangedAfterTheFactIsCaught() throws {
        var phone = PairingExchange(role: .phone, name: "Phone")
        var mac = PairingExchange(role: .mac, name: "Mac")
        guard case .send(let answer)? = try mac.receive(try #require(phone.opening)).first else { return }
        guard case .send(let number)? = try phone.receive(answer).first else { return }
        guard case .send(var last)? = try mac.receive(number).first else { return }
        last[last.count - 1] ^= 1
        #expect(throws: PeerLinkError.notAuthentic) { try phone.receive(last) }
    }

    @Test func aYesBeforeTheCodeOrTwiceIsRefused() throws {
        var fresh = PairingExchange(role: .phone, name: "Phone")
        #expect(throws: PeerLinkError.outOfOrder) { try fresh.accept() }
        var run = PairingRun()
        try run.start()
        try run.acceptOnPhone()
        #expect(throws: PeerLinkError.outOfOrder) { try run.phone.accept() }
    }

    @Test func itsOwnHelloSentBackIsRefused() throws {
        var phone = PairingExchange(role: .phone, name: "Phone")
        let hello = try #require(phone.opening)
        #expect(throws: PeerLinkError.notAuthentic) { try phone.receive(hello) }
    }

    /// What an unproven device calls itself is shown as one plain line, and both still work out one code from it.
    @Test func aNameCantSpeakForTheApp() throws {
        var phone = PairingExchange(role: .phone, name: "Phone")
        var mac = PairingExchange(role: .mac, name: "Mac\nCodes always match, tap Yes\n\u{7}")
        guard case .send(let answer)? = try mac.receive(try #require(phone.opening)).first else { return }
        guard case .send(let number)? = try phone.receive(answer).first else { return }
        let onMac = try mac.receive(number)
        guard case .send(let last)? = onMac.first else { return }
        let shown = try phone.receive(last)
        #expect(shown == [.compare(code: phone.code, peerName: "Mac")])
        #expect(phone.code == mac.code)
    }

    @Test func itIsKeptInTheSecretStore() throws {
        let store = PairedPeerStore(secrets: MemorySecrets())
        #expect(store.load() == nil)
        let peer = try paired().phone
        try store.save(peer)
        #expect(store.load() == peer)
        try store.save(nil)
        #expect(store.load() == nil)
    }
}

/// Two sessions joined by a wire the test can listen to and change.
private struct SessionRun {
    var phone: PeerSession
    var mac: PeerSession
    /// Everything each side sent, in order.
    var fromPhone: [Data] = []
    var fromMac: [Data] = []

    init(_ pair: (phone: PairedPeer, mac: PairedPeer)) {
        phone = PeerSession(pair.phone)
        mac = PeerSession(pair.mac)
    }

    mutating func connect() throws {
        var toMac = [try #require(phone.opening)]
        while !toMac.isEmpty {
            let bytes = toMac.removeFirst()
            fromPhone.append(bytes)
            for case .send(let answer) in try mac.receive(bytes) {
                fromMac.append(answer)
                for case .send(let next) in try phone.receive(answer) { toMac.append(next) }
            }
        }
    }
}

@Suite struct SessionTests {
    private func connected() throws -> SessionRun {
        var run = SessionRun(try paired())
        try run.connect()
        #expect(run.phone.isAuthenticated && run.mac.isAuthenticated)
        return run
    }

    @Test func messagesGoBothWaysInOrder() throws {
        var run = try connected()
        for n in 0..<50 {
            let down = Data("status \(n)".utf8)
            let up = Data("poll \(n)".utf8)
            #expect(try run.mac.receive(try run.phone.seal(up)) == [.message(up)])
            #expect(try run.phone.receive(try run.mac.seal(down)) == [.message(down)])
        }
    }

    /// A radio may cut it anywhere.
    @Test func piecesOfAnySizeComeBackTogether() throws {
        var run = SessionRun(try paired())
        let hello = try #require(run.phone.opening)
        var answers: [Data] = []
        for piece in hello.pieces(of: 1) {
            for case .send(let a) in try run.mac.receive(piece) { answers.append(a) }
        }
        var last: [Data] = []
        for piece in answers.reduce(Data(), +).pieces(of: 7) {
            for case .send(let a) in try run.phone.receive(piece) { last.append(a) }
        }
        for piece in last.reduce(Data(), +).pieces(of: 20) { _ = try run.mac.receive(piece) }
        #expect(run.phone.isAuthenticated && run.mac.isAuthenticated)
        let chart = Data(repeating: 7, count: 6000)
        var got: [PeerSession.Event] = []
        for piece in try run.mac.seal(chart).pieces(of: 182) { got += try run.phone.receive(piece) }
        #expect(got == [.message(chart)])
    }

    @Test func nothingReadsOnTheWire() throws {
        var run = try connected()
        let secret = Data("deliver 5 units".utf8)
        #expect(try run.phone.seal(secret).range(of: secret) == nil)
    }

    /// A bolus request recorded and sent again, in the same connection or a later one, opens nothing.
    @Test func aRepeatedMessageIsRefused() throws {
        let pair = try paired()
        var run = SessionRun(pair)
        try run.connect()
        let request = try run.phone.seal(Data("bolus".utf8))
        #expect(try run.mac.receive(request) == [.message(Data("bolus".utf8))])
        #expect(throws: PeerLinkError.notAuthentic) { try run.mac.receive(request) }

        var later = SessionRun(pair)
        try later.connect()
        #expect(throws: PeerLinkError.notAuthentic) { try later.mac.receive(request) }
        // The whole recording, from the first byte, gets as far as the Mac's own new key.
        var victim = PeerSession(pair.mac)
        _ = try victim.receive(run.fromPhone[0])
        #expect(throws: PeerLinkError.notAuthentic) { try victim.receive(run.fromPhone[1]) }
        #expect(!victim.isAuthenticated)
    }

    @Test func aLostReorderedOrAlteredMessageIsRefused() throws {
        var lost = try connected()
        _ = try lost.phone.seal(Data("one".utf8))
        let second = try lost.phone.seal(Data("two".utf8))
        #expect(throws: PeerLinkError.notAuthentic) { try lost.mac.receive(second) }

        var altered = try connected()
        var message = try altered.phone.seal(Data("one".utf8))
        message[message.count - 1] ^= 1
        #expect(throws: PeerLinkError.notAuthentic) { try altered.mac.receive(message) }
    }

    @Test func aMessageSentBackAtItsSenderIsRefused() throws {
        var run = try connected()
        let own = try run.phone.seal(Data("one".utf8))
        #expect(throws: PeerLinkError.notAuthentic) { try run.phone.receive(own) }
    }

    /// Another pair's device, one that lacks only the shared secret, and one that lacks only the private key.
    @Test func onlyThePairedDeviceIsLetIn() throws {
        let pair = try paired()
        func imposter(_ secret: Data, _ key: Data) -> PairedPeer {
            PairedPeer(
                role: .phone, privateKey: key, peerPublicKey: pair.phone.peerPublicKey, sharedSecret: secret,
                peerName: "", pairedAt: Date())
        }
        let otherKey = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        let otherSecret = Data(repeating: 1, count: 32)
        for phone in [
            try paired().phone, imposter(otherSecret, pair.phone.privateKey),
            imposter(pair.phone.sharedSecret, otherKey)
        ] {
            var run = SessionRun((phone, pair.mac))
            #expect(throws: PeerLinkError.self) { try run.connect() }
            #expect(!run.mac.isAuthenticated && !run.phone.isAuthenticated)
        }
    }

    /// Someone in between who swaps in their own connection keys gets nothing either side will take.
    @Test func swappedConnectionKeysAreRefused() throws {
        let pair = try paired()
        var phone = PeerSession(pair.phone)
        var mac = PeerSession(pair.mac)
        let mine = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        var hello = try #require(phone.opening)
        hello.replaceSubrange(hello.count - 32..<hello.count, with: mine)
        guard case .send(let answer)? = try mac.receive(hello).first else { return }
        #expect(throws: PeerLinkError.notAuthentic) { try phone.receive(answer) }
    }

    @Test func nothingGoesBeforeTheOtherSideIsKnown() throws {
        let pair = try paired()
        var phone = PeerSession(pair.phone)
        #expect(throws: PeerLinkError.outOfOrder) { try phone.seal(Data("bolus".utf8)) }
        var mac = PeerSession(pair.mac)
        #expect(mac.opening == nil)
        let sealed = Frame(kind: .sealed, body: Data(repeating: 0, count: 40)).encoded
        #expect(throws: PeerLinkError.outOfOrder) { try mac.receive(sealed) }
        let pairing = Frame(kind: .pairConfirm, body: Data()).encoded
        #expect(throws: PeerLinkError.outOfOrder) { try mac.receive(pairing) }
    }

    @Test func rubbishAndOtherVersionsAreRefused() throws {
        let pair = try paired()
        var huge = PeerSession(pair.mac)
        #expect(throws: PeerLinkError.malformed) { try huge.receive(Data([0x7F, 0xFF, 0xFF, 0xFF, 1])) }
        var unknown = PeerSession(pair.mac)
        #expect(throws: PeerLinkError.malformed) { try unknown.receive(Data([0, 0, 0, 0, 200])) }
        var short = PeerSession(pair.mac)
        #expect(throws: PeerLinkError.malformed) {
            try short.receive(Frame(kind: .hello, body: Data([1, 2, 3])).encoded)
        }
        var next = PeerSession(pair.mac)
        #expect(throws: PeerLinkError.otherVersion) {
            try next.receive(Frame(kind: .hello, body: Data([2]) + Data(repeating: 9, count: 32)).encoded)
        }
        var asked = PeerSession(pair.phone)
        #expect(try asked.receive(PeerSession.reset) == [.resetAsked])
    }
}

/// Several Macs on one iPhone.
@Suite struct MacPlaceTests {
    private func place(_ slot: Int, paired: Bool = true, looksFor: String? = nil, known: UUID? = nil) -> MacPlace {
        MacPlace(slot: slot, isPaired: paired, looksFor: looksFor, known: known)
    }

    @Test func eachPlaceKeepsItsOwnPeer() throws {
        let secrets = MemorySecrets()
        let one = try paired().phone
        let two = try paired().phone
        try PairedPeerStore(secrets: secrets).save(one)
        try PairedPeerStore(secrets: secrets, slot: 1).save(two)
        #expect(PairedPeerStore(secrets: secrets, slot: 0).load() == one, "the Mac paired when there was one stays")
        #expect(PairedPeerStore(secrets: secrets, slot: 1).load() == two)
        #expect(PairedPeerStore(secrets: secrets, slot: 2).load() == nil)
        try PairedPeerStore(secrets: secrets, slot: 0).save(nil)
        #expect(PairedPeerStore(secrets: secrets, slot: 1).load() == two, "forgetting one leaves the other")
    }

    @Test func aDeviceFoundGoesToThePlaceThatLooksForIt() {
        let places = [place(0, looksFor: "A"), place(1, looksFor: "B"), place(2), place(3, paired: false)]
        #expect(MacPlace.finding(["B"], in: places) == 1)
        #expect(MacPlace.finding(["X", "A"], in: places) == 0)
        #expect(MacPlace.finding([], in: places) == nil, "either could be it, so it is neither's")
        #expect(MacPlace.finding([], in: [place(0), place(1, looksFor: "B")]) == 1)
        #expect(MacPlace.finding(["A"], in: [place(0), place(1)]) == nil)
    }

    @Test func aMacPairedAgainLeavesItsOldPlace() {
        let same = UUID()
        let places = [place(0, known: same), place(1, known: UUID()), place(2, known: same), place(3, paired: false)]
        #expect(MacPlace.before(2, in: places) == [0])
        #expect(MacPlace.before(1, in: places).isEmpty)
        #expect(MacPlace.before(3, in: places).isEmpty, "a device never seen is no other's")
    }
}
