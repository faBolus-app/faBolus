import Foundation
import Testing

@testable import PeerLink

/// Both ends joined by a radio that delivers in order and can go away at any moment, on one clock.
private struct Radio {
    var phone = PhoneEnd()
    var mac = MacEnd()
    var now = 0.0
    let phoneID = UUID()
    var size = 64
    var advertised: UUID?
    var looking: UUID?
    var connected = false
    var inRange = true
    var phoneEvents: [PhoneEnd.Event] = []
    var macEvents: [PhoneEnd.Event] = []
    private var toPhone: [PhoneEnd.Input] = []
    private var toMac: [MacEnd.Input] = []

    init() {
        give(phone: .bluetooth(on: true))
        give(mac: .bluetooth(on: true))
        settle()
    }

    mutating func give(phone input: PhoneEnd.Input) { toPhone.append(input) }
    mutating func give(mac input: MacEnd.Input) { toMac.append(input) }

    mutating func settle(limit: Int = 5000) {
        var steps = 0
        while steps < limit {
            steps += 1
            if !toPhone.isEmpty {
                for effect in phone.handle(toPhone.removeFirst(), now: now) { perform(effect) }
            } else if !toMac.isEmpty {
                for effect in mac.handle(toMac.removeFirst(), now: now) { perform(effect) }
            } else if inRange, !connected, let looking, looking == advertised {
                connect()
            } else {
                return
            }
        }
        Issue.record("the two ends never stop talking")
    }

    private mutating func connect() {
        connected = true
        looking = nil
        toPhone += [.connected, .ready(size: size)]
        toMac.append(.subscribed(phoneID, size: size))
    }

    mutating func cut() {
        guard connected else { return }
        connected = false
        // Nothing still in the air arrives.
        toPhone = [.disconnected]
        toMac = [.unsubscribed(phoneID)]
    }

    private mutating func perform(_ effect: PhoneEnd.Effect) {
        switch effect {
        case .look(let service, _): looking = service
        case .stopLooking: looking = nil
        case .disconnect:
            guard connected else { return }
            connected = false
            toPhone.append(.disconnected)
            toMac.append(.unsubscribed(phoneID))
        case .write(let chunk):
            guard connected else { return }
            #expect(chunk.count <= size)
            toMac.append(.received(phoneID, chunk))
            toPhone.append(.wrote(ok: true))
        case .wake: break
        case .event(let event): phoneEvents.append(event)
        }
    }

    private mutating func perform(_ effect: MacEnd.Effect) {
        switch effect {
        case .advertise(let service):
            advertised = service
        case .send(let chunk, let id):
            #expect(chunk.count <= size)
            if connected, id == phoneID { toPhone.append(.received(chunk)) }
            toMac.append(.sentChunk(id))
        case .wake: break
        case .event(let event): macEvents.append(event)
        }
    }

    mutating func wait(_ seconds: Double) {
        for _ in 0..<Int(seconds.rounded(.up)) {
            now += 1
            give(phone: .tick)
            give(mac: .tick)
            settle()
        }
    }

    var bothAvailable: Bool { phone.isAvailable && mac.isAvailable }

    static func messages(_ events: [PhoneEnd.Event]) -> [Data] {
        events.compactMap { if case .message(let m) = $0 { m } else { nil } }
    }

    mutating func usePair() throws {
        let pair = try paired()
        give(phone: .peer(pair.phone))
        give(mac: .peer(pair.mac))
        settle()
    }
}

@Suite struct LinkEndsTests {
    @Test func pairedEndsFindEachOtherAndTalk() throws {
        var radio = Radio()
        try radio.usePair()
        #expect(radio.bothAvailable)
        let chart = Data(repeating: 9, count: 5000)
        radio.give(mac: .send(Data("poll".utf8), token: 1))
        radio.give(phone: .send(chart, token: 7))
        radio.give(phone: .send(Data("status".utf8), token: 8))
        radio.settle()
        #expect(Radio.messages(radio.macEvents) == [chart, Data("status".utf8)])
        #expect(Radio.messages(radio.phoneEvents) == [Data("poll".utf8)])
        let sent = radio.phoneEvents.filter { if case .sent = $0 { true } else { false } }
        #expect(sent == [.sent(token: 7, ok: true), .sent(token: 8, ok: true)])
        #expect(radio.macEvents.contains(.sent(token: 1, ok: true)))
    }

    /// The whole of pairing, whichever user answers last: both keep the pair and meet again on its own service.
    @Test(arguments: [true, false]) func pairingEndsWithBothConnected(phoneLast: Bool) throws {
        var radio = Radio()
        radio.give(mac: .beginPairing(PairingExchange(role: .mac, name: "Mac")))
        radio.give(phone: .beginPairing(PairingExchange(role: .phone, name: "Phone")))
        radio.settle()
        func code(_ events: [PhoneEnd.Event]) -> String? {
            events.compactMap { if case .compare(let code, _) = $0 { code } else { nil } }.first
        }
        #expect(code(radio.phoneEvents) != nil && code(radio.phoneEvents) == code(radio.macEvents))
        #expect(!radio.bothAvailable)
        for step in 0..<2 {
            if (step == 1) == phoneLast { radio.give(phone: .acceptCode) } else { radio.give(mac: .acceptCode) }
            radio.settle()
        }
        radio.wait(5)
        func pair(_ events: [PhoneEnd.Event]) -> PairedPeer? {
            events.compactMap { if case .paired(let p) = $0 { p } else { nil } }.first
        }
        let kept = try #require(pair(radio.phoneEvents))
        #expect(kept.sharedSecret == pair(radio.macEvents)?.sharedSecret)
        #expect(radio.advertised == kept.serviceID)
        #expect(radio.bothAvailable)
    }

    /// The connection ends while the user is comparing: nothing is kept, and nothing tries again by itself.
    @Test func aPairingCutShortKeepsNothing() {
        var radio = Radio()
        radio.give(mac: .beginPairing(PairingExchange(role: .mac, name: "Mac")))
        radio.give(phone: .beginPairing(PairingExchange(role: .phone, name: "Phone")))
        radio.settle()
        radio.cut()
        radio.settle()
        radio.wait(120)
        #expect(radio.phoneEvents.last == .pairingFailed(nil) && radio.macEvents.last == .pairingFailed(nil))
        #expect(radio.advertised == nil && radio.looking == nil && !radio.connected)
    }

    @Test func itComesBackAfterEachBreakAndSaysWhatDidntGo() throws {
        var radio = Radio()
        try radio.usePair()
        for round in 0..<5 {
            radio.inRange = false
            radio.cut()
            radio.settle()
            #expect(!radio.phone.isAvailable && !radio.mac.isAvailable)
            radio.give(mac: .send(Data("bolus".utf8), token: round))
            radio.give(phone: .send(Data("status".utf8), token: round))
            radio.settle()
            #expect(radio.macEvents.last == .sent(token: round, ok: false))
            #expect(radio.phoneEvents.last == .sent(token: round, ok: false))
            radio.inRange = true
            radio.settle()
            #expect(radio.bothAvailable, "a good connection that ended is looked for again at once")
        }
        #expect(Radio.messages(radio.macEvents).isEmpty && Radio.messages(radio.phoneEvents).isEmpty)
    }

    /// iOS ended the phone app and started it again with the radio still connected: the new one's words are never
    /// read as the rest of the old one's, even halfway through a message.
    @Test func aRestartedPhoneStartsANewConversation() throws {
        let pair = try paired()
        var radio = Radio()
        radio.give(phone: .peer(pair.phone))
        radio.give(mac: .peer(pair.mac))
        radio.settle()
        // The first piece of a long message, and then nothing more from that process.
        let half = radio.phone.handle(.send(Data(repeating: 1, count: 1000), token: 1), now: radio.now)
        for case .write(let chunk) in half { radio.give(mac: .received(radio.phoneID, chunk)) }
        radio.phone = PhoneEnd()
        radio.give(phone: .bluetooth(on: true))
        radio.give(phone: .peer(pair.phone))
        radio.give(phone: .connected)
        radio.give(phone: .ready(size: radio.size))
        radio.settle()
        radio.wait(5)
        #expect(radio.bothAvailable)
        radio.give(phone: .send(Data("status".utf8), token: 2))
        radio.settle()
        #expect(Radio.messages(radio.macEvents) == [Data("status".utf8)])
    }

    /// The Mac app was opened again with the radio still connected.
    @Test func aRestartedMacIsFoundAgain() throws {
        let pair = try paired()
        var radio = Radio()
        radio.give(phone: .peer(pair.phone))
        radio.give(mac: .peer(pair.mac))
        radio.settle()
        radio.mac = MacEnd()
        radio.give(mac: .bluetooth(on: true))
        radio.give(mac: .peer(pair.mac))
        radio.give(mac: .subscribed(radio.phoneID, size: radio.size))
        radio.give(phone: .send(Data("status".utf8), token: 1))
        radio.settle()
        radio.wait(5)
        #expect(radio.bothAvailable)
    }

    /// Strangers connect to what the Mac advertises, say anything, and get nothing; the phone still gets in.
    @Test func strangersGetNothingAndDontKeepThePhoneOut() throws {
        let pair = try paired()
        var mac = MacEnd()
        var out = mac.handle(.bluetooth(on: true), now: 0) + mac.handle(.peer(pair.mac), now: 0)
        for n in 0..<20 {
            let stranger = UUID()
            out += mac.handle(.subscribed(stranger, size: 64), now: 0)
            out += mac.handle(.received(stranger, Data([1]) + Data(repeating: UInt8(n), count: 40)), now: 0)
            out += mac.handle(.received(stranger, Data([0, 1, 2, 3])), now: 0)
        }
        #expect(!out.contains { if case .event = $0 { true } else { false } })
        #expect(mac.handle(.send(Data("bolus".utf8), token: 1), now: 0) == [.event(.sent(token: 1, ok: false))])
        var radio = Radio()
        radio.mac = mac
        radio.advertised = pair.mac.serviceID
        radio.give(phone: .peer(pair.phone))
        radio.settle()
        #expect(radio.bothAvailable)
    }

    /// A Mac that never answers is given up, and tried again less and less often.
    @Test func aSilentMacIsRetriedSlowly() throws {
        var phone = PhoneEnd()
        _ = phone.handle(.bluetooth(on: true), now: 0)
        var looks: [Int] = []
        for second in 0..<400 {
            var inputs: [PhoneEnd.Input] = second == 0 ? [.peer(try paired().phone)] : [.tick]
            while !inputs.isEmpty {
                for effect in phone.handle(inputs.removeFirst(), now: Double(second)) {
                    switch effect {
                    case .look:
                        looks.append(second)
                        inputs += [.connected, .ready(size: 64)]
                    case .write: inputs.append(.wrote(ok: true))
                    case .disconnect: inputs.append(.disconnected)
                    default: break
                    }
                }
            }
        }
        #expect(looks == [0, 22, 52, 102, 182, 262, 342])
    }

    /// A Mac in range with its app closed is looked for by its service at once, with no timer: a suspended app has
    /// none, and the service appearing is what wakes it.
    @Test func aClosedMacAppIsWaitedForWithoutATimer() throws {
        var phone = PhoneEnd()
        _ = phone.handle(.bluetooth(on: true), now: 0)
        let peer = try paired().phone
        #expect(phone.handle(.peer(peer), now: 0) == [.look(peer.serviceID, known: true)])
        _ = phone.handle(.connected, now: 1)
        #expect(phone.handle(.notThere, now: 1) == [.look(peer.serviceID, known: false)])
    }

    /// A connect refused at once is asked for again only after a wait.
    @Test func aConnectThatFailsAtOnceIsntRepeatedAtOnce() throws {
        var phone = PhoneEnd()
        _ = phone.handle(.bluetooth(on: true), now: 0)
        _ = phone.handle(.peer(try paired().phone), now: 0)
        for (now, wait) in [(0.0, 2.0), (2, 10), (12, 30)] {
            #expect(phone.handle(.disconnected, now: now) == [.wake(after: wait)])
            let again = phone.handle(.tick, now: now + wait)
            #expect(again.contains { if case .look = $0 { true } else { false } })
        }
    }

    /// The phone gives one try too, however its connection to the other side goes wrong. By then the other side may
    /// know the phone's secret number, so a second go at the same exchange could be steered to any code.
    @Test(arguments: 0..<5) func thePhoneNeverBeginsAPairingTwice(way: Int) throws {
        var phone = PhoneEnd()
        _ = phone.handle(.bluetooth(on: true), now: 0)
        _ = phone.handle(.beginPairing(PairingExchange(role: .phone, name: "Phone")), now: 0)
        _ = phone.handle(.connected, now: 0)
        guard case .write(let hello)? = phone.handle(.ready(size: 512), now: 0).first else { return }
        // The other side answers as far as learning the phone's number.
        var other = PairingExchange(role: .mac, name: "Mac")
        guard case .send(let answer)? = try other.receive(Data(hello.dropFirst())).first else { return }
        _ = phone.handle(.wrote(ok: true), now: 0)
        let told = phone.handle(.received(Chunk.split(answer, size: 512, starting: true)[0]), now: 0)
        #expect(told.contains { if case .write = $0 { true } else { false } }, "the number has gone")
        var after: [PhoneEnd.Effect] = []
        switch way {
        case 0: after = phone.handle(.received(Data([1, 0, 0, 0, 0, 4])), now: 1)
        case 1: after = phone.handle(.wrote(ok: false), now: 1)
        case 2: after = phone.handle(.bluetooth(on: false), now: 1) + phone.handle(.bluetooth(on: true), now: 1)
        case 3: after = phone.handle(.disconnected, now: 1)
        default: after = phone.handle(.ready(size: 512), now: 1)
        }
        #expect(after.contains { if case .event(.pairingFailed) = $0 { true } else { false } }, "the user is told")
        for second in 2..<200 { after += phone.handle(.tick, now: Double(second)) }
        #expect(!after.contains { if case .look = $0 { true } else { false } }, "nothing begins again by itself")
    }

    /// Whoever pairs with the Mac gets one try. Beginning again, in any way, ends the pairing: the numbers of a
    /// second try would be known beforehand.
    @Test(arguments: 0..<4) func aPairingIsNeverBegunTwice(way: Int) throws {
        var mac = MacEnd()
        _ = mac.handle(.bluetooth(on: true), now: 0)
        _ = mac.handle(.beginPairing(PairingExchange(role: .mac, name: "Mac")), now: 0)
        let other = UUID()
        let hello = Chunk.split(
            try #require(PairingExchange(role: .phone, name: "Phone").opening), size: 512, starting: true)[0]
        _ = mac.handle(.subscribed(other, size: 512), now: 0)
        let first = mac.handle(.received(other, hello), now: 0)
        #expect(first.contains { if case .send = $0 { true } else { false } })
        var after: [MacEnd.Effect] = []
        switch way {
        case 0: after = mac.handle(.subscribed(other, size: 512), now: 1)
        case 1: after = mac.handle(.received(other, hello), now: 1)
        case 2: after = mac.handle(.peer(try paired().mac), now: 1)
        default: for _ in 0..<5 { after += mac.handle(.subscribed(UUID(), size: 512), now: 1) }
        }
        #expect(after.contains(.event(.pairingFailed(nil))))
        #expect(!after.contains(.advertise(PhoneEnd.pairingServiceID)))
        _ = mac.handle(.subscribed(other, size: 512), now: 2)
        let second = mac.handle(.received(other, hello), now: 2)
        #expect(!second.contains { if case .event = $0 { true } else { false } })
    }

    /// Forgetting the Mac ends the connection, and neither side is found again.
    @Test func forgettingEndsIt() throws {
        var radio = Radio()
        try radio.usePair()
        radio.give(phone: .peer(nil))
        radio.settle()
        radio.wait(60)
        #expect(!radio.phone.isAvailable && !radio.mac.isAvailable && radio.looking == nil)
    }

    @Test func turningBluetoothOffAndOnComesBack() throws {
        var radio = Radio()
        try radio.usePair()
        radio.connected = false
        radio.give(phone: .bluetooth(on: false))
        radio.give(mac: .unsubscribed(radio.phoneID))
        radio.settle()
        #expect(!radio.phone.isAvailable && radio.phoneEvents.last == .available(false))
        radio.give(phone: .bluetooth(on: true))
        radio.settle()
        #expect(radio.bothAvailable)
    }
}
