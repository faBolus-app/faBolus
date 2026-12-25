import Foundation
import Testing

@testable import RemoteProtocol

/// A message is either read in full or refused: nothing out of range, mistyped or contradictory gets in.
@Suite struct DecodeTests {
    private func message(_ kind: String, _ payload: [String: WireValue]) -> WireValue {
        .object(["version": .int(2), "kind": .string(kind), "payload": .object(payload)])
    }

    private func payload(of fixture: String) -> [String: WireValue] {
        guard let f = GoldenFixtures.fixtures.first(where: { $0.name == fixture }),
            case .object(let o) = f.wire, case .object(let p)? = o["payload"]
        else { return [:] }
        return p
    }

    private func refused(_ value: WireValue) -> Bool {
        if case .malformed = RemoteMessage.receive(value) { return true }
        return false
    }

    /// A review lists what it clears, or says why there's none: never both, never an empty list.
    @Test func aReviewIsAListOrAReasonNeverBoth() {
        var p = payload(of: "unknownReview")
        p["problem"] = .string("pumpNotRead")
        #expect(refused(message("unknownReview", p)))
        p = payload(of: "unknownReview")
        p["outcomes"] = .array([])
        #expect(refused(message("unknownReview", p)))
        p = payload(of: "unknownReview-not-read")
        p["iobMU"] = .int(0)
        #expect(refused(message("unknownReview", p)))
        p = payload(of: "unknownReview")
        p["outcomes"] = .array(Array(repeating: .object(["mU": .int(1000), "at": .int(GoldenFixtures.now)]), count: 9))
        #expect(refused(message("unknownReview", p)))
    }

    /// An extended request names its whole split; a duration past a day or a share past 100 isn't read.
    @Test func anExtendedRequestNamesItsWholeSplit() {
        var p = payload(of: "bolus-carbs-extended")
        p["extended"] = .object(["nowPercent": .int(50), "durationSec": .int(7200), "nowMU": .int(3000)])
        #expect(refused(message("bolus", p)))
        p["extended"] = .object([
            "nowPercent": .int(101), "durationSec": .int(7200), "nowMU": .int(3000), "laterMU": .int(3000)
        ])
        #expect(refused(message("bolus", p)))
        p["extended"] = .object([
            "nowPercent": .int(50), "durationSec": .int(86_401), "nowMU": .int(3000), "laterMU": .int(3000)
        ])
        #expect(refused(message("bolus", p)))
    }

    /// The status's additions are absent unless they say something, so a status reads the same to a remote
    /// from before them.
    @Test func theStatusSaysReviewableAndExtendedOnlyWhenSo() {
        guard case .object(let plain) = RemoteMessage.status(GoldenFixtures.status).wire,
            case .object(let payload)? = plain["payload"], case .object(let bolus)? = payload["bolus"]
        else {
            Issue.record("no bolus object")
            return
        }
        #expect(bolus["reviewUnknown"] == nil && bolus["extended"] == nil)
        let p = self.payload(of: "status-outcome-unknown-reviewable")
        guard case .object(let gate)? = p["bolus"] else {
            Issue.record("no bolus object")
            return
        }
        #expect(gate["reviewUnknown"] == .bool(true))
    }

    /// The watch's 32-bit floats would change a dose in transit, so insulin is never a float.
    @Test func aFloatWhereAnIntegerBelongsIsRefused() {
        var p = payload(of: "bolus-units")
        p["mU"] = .double(4000)
        #expect(refused(message("bolus", p)))
        p["mU"] = .double(4.0)
        #expect(refused(message("bolus", p)))
    }

    /// Confirmations are known tokens, each once, and only on a request that wasn't delivered.
    @Test func confirmationsAreKnownTokensOnAnUndeliveredRequest() {
        var p = payload(of: "bolus-carbs-confirmed")
        p["confirmed"] = .array([.string("lowInsulin"), .string("lowInsulin")])
        #expect(refused(message("bolus", p)))
        p["confirmed"] = .array([.string("youSaidSo")])
        #expect(refused(message("bolus", p)))
        p["confirmed"] = nil
        guard case .message(.bolus(let none)) = RemoteMessage.receive(message("bolus", p)) else {
            Issue.record("a bolus without confirmations didn't read")
            return
        }
        #expect(none.confirmed.isEmpty)

        var o = payload(of: "bolusOutcome-confirm")
        o["outcome"] = .string("delivered")
        #expect(refused(message("bolusOutcome", o)))
        o["outcome"] = .string("refused")
        #expect(!refused(message("bolusOutcome", o)))
    }

    /// A poll says the user acted only when it says so: absent is no deliberate action, and a poll that isn't
    /// one is never written with the key, so a phone from before it reads it the same.
    @Test func aPollSaysTheUserActedOnlyWhenTrue() {
        guard case .message(.poll(let empty)) = RemoteMessage.receive(message("poll", payload(of: "poll-empty"))),
            case .message(.poll(let acted)) = RemoteMessage.receive(message("poll", payload(of: "poll-user-acted")))
        else {
            Issue.record("a poll didn't read")
            return
        }
        #expect(!empty.userActed)
        #expect(acted.userActed)
        #expect(payload(of: "poll")["userActed"] == nil)
        var p = payload(of: "poll-user-acted")
        p["userActed"] = .string("yes")
        #expect(refused(message("poll", p)))
    }

    @Test func outOfRangeValuesAreRefused() {
        var p = payload(of: "bolus-units")
        p["mU"] = .int(-50)
        #expect(refused(message("bolus", p)))
        p = payload(of: "bolus-carbs")
        p["carbsG"] = .int(1000)
        #expect(refused(message("bolus", p)))
        p = payload(of: "bolus-units")
        p["sentAt"] = .int(0)
        #expect(refused(message("bolus", p)))
        p["sentAt"] = .int(2_147_483_648)
        #expect(refused(message("bolus", p)))
    }

    /// A calculator request's food entry is grams or, with carbs off, units: one of the two, never both.
    @Test func aCalculatorRequestHasOneFoodEntry() {
        var p = payload(of: "bolus-insulin-food")
        guard case .message(.bolus(let insulin)) = RemoteMessage.receive(message("bolus", p)) else {
            Issue.record("an insulin food request didn't read")
            return
        }
        #expect(insulin.amount == .insulinCalculator(foodMilliunits: 3000, estimateMilliunits: 3800))
        p["carbsG"] = .int(30)
        #expect(refused(message("bolus", p)))
        p["carbsG"] = nil
        p["foodMU"] = nil
        #expect(refused(message("bolus", p)))
    }

    /// The last auto-correction is a time and nothing else: absent reads as none known, and a time out of
    /// range or of the wrong type is refused rather than read as zero.
    @Test func theLastAutoCorrectionIsATimeOnly() {
        var p = payload(of: "status")
        guard case .message(.status(let golden)) = RemoteMessage.receive(message("status", p)) else {
            Issue.record("golden status didn't read")
            return
        }
        #expect(golden.lastAutoCorrectionAt == GoldenFixtures.now - 2700)
        p["lastAutoCorrection"] = nil
        guard case .message(.status(let none)) = RemoteMessage.receive(message("status", p)) else {
            Issue.record("status without it didn't read")
            return
        }
        #expect(none.lastAutoCorrectionAt == nil)
        p["lastAutoCorrection"] = .object(["at": .int(0)])
        #expect(refused(message("status", p)))
        p["lastAutoCorrection"] = .object(["at": .double(1_793_534_400)])
        #expect(refused(message("status", p)))
    }

    /// A window of 0 minutes, the phone's "nothing counts as current", reads as itself; below 0 is refused.
    @Test func aZeroMinuteWindowIsAWindow() {
        var config = GoldenFixtures.config
        config.glucoseStaleMinutes = 0
        config.iobStaleMinutes = 0
        config.therapyStaleMinutes = 0
        config.pumpStatusStaleMinutes = 0
        guard case .message(.config(let read)) = RemoteMessage.receive(RemoteMessage.config(config).wire) else {
            Issue.record("a config with zero windows didn't read")
            return
        }
        #expect(read == config)
        config.iobStaleMinutes = -1
        #expect(refused(RemoteMessage.config(config).wire))
    }

    @Test func aMissingOrEmptyRequestIdIsRefused() {
        var p = payload(of: "bolus-units")
        p["requestId"] = nil
        #expect(refused(message("bolus", p)))
        p["requestId"] = .string("")
        #expect(refused(message("bolus", p)))
        p["requestId"] = .string(String(repeating: "x", count: 65))
        #expect(refused(message("bolus", p)))
    }

    /// A carb request needs the watch's estimate; a units request needs its units.
    @Test func eachModeNeedsItsAmount() {
        var p = payload(of: "bolus-carbs")
        p["estimateMU"] = nil
        #expect(refused(message("bolus", p)))
        p = payload(of: "bolus-units")
        p["mode"] = .string("carbs")
        #expect(refused(message("bolus", p)))
        p = payload(of: "bolus-units")
        p["mode"] = .string("extended")
        #expect(refused(message("bolus", p)))
    }

    @Test func aStatusWhoseGateContradictsItselfIsRefused() {
        var p = payload(of: "status")
        p["bolus"] = .object(["canBolus": .bool(true), "blockReason": .string("readOnly")])
        #expect(refused(message("status", p)))
        p["bolus"] = .object(["canBolus": .bool(false)])
        #expect(refused(message("status", p)))
    }

    @Test func unknownTokensAreRefused() {
        var p = payload(of: "status")
        p["pumpLink"] = .string("teleporting")
        #expect(refused(message("status", p)))
        p = payload(of: "bolusOutcome-delivered")
        p["outcome"] = .string("probably")
        #expect(refused(message("bolusOutcome", p)))
    }

    /// The revision is the content's digest; one that doesn't match is a corrupt config, not one to adopt.
    @Test func aConfigWhoseRevisionDoesNotMatchIsRefused() {
        var p = payload(of: "config")
        p["revision"] = .string("0000000000000000")
        #expect(refused(message("config", p)))
        p = payload(of: "config")
        p["chartHours"] = .array([.int(3)])
        #expect(refused(message("config", p)))
    }

    /// The plot style is written only when it is a line, so a config without it (every config before the field)
    /// reads as dots, and an unknown style is refused like any unknown token.
    @Test func thePlotStyleIsDotsUnlessTheConfigSaysLine() {
        guard case .message(.config(let dots)) = RemoteMessage.receive(message("config", payload(of: "config"))),
            case .message(.config(let line)) = RemoteMessage.receive(message("config", payload(of: "config-line")))
        else {
            Issue.record("a golden config didn't read")
            return
        }
        #expect(dots.plotStyle == .dots)
        #expect(line.plotStyle == .line)
        guard case .object(let glucose)? = payload(of: "config")["glucose"] else {
            Issue.record("the config has no glucose object")
            return
        }
        #expect(glucose["plotStyle"] == nil)
        var p = payload(of: "config-line")
        guard case .object(var g)? = p["glucose"] else { return }
        g["plotStyle"] = .string("bars")
        p["glucose"] = .object(g)
        #expect(refused(message("config", p)))
    }

    /// The whole Details list goes in `detailRows`, beside a `details` every remote reads: an earlier watch app
    /// refuses a config whose `details` names a row it doesn't know, and with it the bolus settings.
    @Test func theDetailRowsNeverReachAnEarlierRemotesList() {
        guard case .message(.config(let usual)) = RemoteMessage.receive(message("config", payload(of: "config"))),
            case .message(.config(let own)) = RemoteMessage.receive(
                message("config", payload(of: "config-detail-rows")))
        else {
            Issue.record("a golden config didn't read")
            return
        }
        #expect(payload(of: "config")["detailRows"] == nil)
        #expect(usual.detailsOrder.suffix(2) == [.alerts, .version])
        #expect(own.detailsOrder == [.iob, .alerts, .maxBasal])
        #expect(payload(of: "config-detail-rows")["details"] == .array([.string("iob"), .string("maxBasal")]))
        var p = payload(of: "config")
        p["details"] = .array([.string("iob"), .string("version")])
        #expect(refused(message("config", p)))
        // The two lists must agree.
        p = payload(of: "config-detail-rows")
        p["details"] = .array([.string("iob")])
        #expect(refused(message("config", p)))
        var none = GoldenFixtures.config
        none.detailsOrder = []
        guard case .object(let wire) = none.wire,
            case .message(.config(let read)) = RemoteMessage.receive(message("config", wire))
        else {
            Issue.record("a config with no rows didn't read")
            return
        }
        #expect(read == none)
    }

    /// The clock screen goes in a field of its own, absent while the screen is as it was before it, so an earlier
    /// watch app reads the rest and keeps its bolus settings. A token the phone never writes is refused whole.
    @Test func theClockScreenIsAbsentUnlessChosen() {
        #expect(payload(of: "config")["clock"] == nil)
        guard case .message(.config(let own)) = RemoteMessage.receive(message("config", payload(of: "config-clock")))
        else {
            Issue.record("the golden clock config didn't read")
            return
        }
        #expect(own.clock?.places[.left] == .init(.reservoir, .icon))
        #expect(own.clock?.places[.top] == nil)
        var rest = own
        rest.clock = nil
        #expect(rest == GoldenFixtures.config)
        #expect(own.revision != rest.revision)
        for (place, shown) in [("middle", "iob"), ("left", "horoscope")] {
            var p = payload(of: "config-clock")
            p["clock"] = .object([
                "settingsMinutes": .int(15),
                "places": .object([place: .object(["show": .string(shown), "style": .string("icon")])])
            ])
            #expect(refused(message("config", p)))
        }
        guard
            case .message(.config(let analog)) = RemoteMessage.receive(
                message("config", payload(of: "config-clock-analog")))
        else {
            Issue.record("the golden analog config didn't read")
            return
        }
        #expect(analog.clock?.analog == .init(hands: .dauphine, dial: .numbers, secondHand: true, glucoseDial: true))
        #expect(own.clock?.analog == nil)
        // An emptied screen isn't the usual one.
        var none = GoldenFixtures.config
        none.clock = ClockScreen(places: [:], settingsStaleMinutes: 15)
        #expect(RemoteMessage.receive(RemoteMessage.config(none).wire) == .message(.config(none)))
    }

    /// Where the clock screen shows a bolus, and the watch going there after one, are absent unless chosen, so a config
    /// without them reads, and digests, as before them.
    @Test func theBolusOnTheClockScreenIsAbsentUnlessChosen() {
        guard
            case .message(.config(let chosen)) = RemoteMessage.receive(
                message("config", payload(of: "config-clock-bolus"))),
            case .object(let bolus)? = payload(of: "config")["bolus"],
            case .object(let clock)? = payload(of: "config-clock-analog")["clock"]
        else {
            Issue.record("a golden config didn't read")
            return
        }
        #expect(chosen.clock?.bolus == .left)
        #expect(chosen.afterSend == .clock)
        #expect(bolus["afterSend"] == nil && clock["bolus"] == nil)
        #expect(GoldenFixtures.config.afterSend == nil && GoldenFixtures.configClock.clock?.bolus == nil)
        for (part, key) in [("clock", "bolus"), ("bolus", "afterSend")] {
            var p = payload(of: "config-clock-bolus")
            guard case .object(var o)? = p[part] else { return }
            o[key] = .string("middle")
            p[part] = .object(o)
            #expect(refused(message("config", p)))
        }
    }

    /// The cartridge's size and low, and the session's end, are absent unless known.
    @Test func theLevelsAreAbsentUnlessKnown() {
        guard case .object(let plain)? = payload(of: "status")["reservoir"],
            case .message(.status(let levels)) = RemoteMessage.receive(
                message("status", payload(of: "status-levels")))
        else {
            Issue.record("a golden status didn't read")
            return
        }
        #expect(plain["fullMU"] == nil && plain["low"] == nil)
        #expect(levels.reservoirFullMilliunits == 200_000 && levels.reservoirLow)
        #expect(levels.cgmSession?.value.endsAt == GoldenFixtures.now + 7 * 86400)
    }

    /// Auto-accept corrections is written only when on, so a config without it (every config before the
    /// field) reads as off, and the watch asks.
    @Test func autoAcceptCorrectionIsOffUnlessTheConfigSaysSo() {
        guard case .message(.config(let off)) = RemoteMessage.receive(message("config", payload(of: "config"))),
            case .message(.config(let on)) = RemoteMessage.receive(
                message("config", payload(of: "config-auto-correction")))
        else {
            Issue.record("a golden config didn't read")
            return
        }
        #expect(!off.autoAcceptCorrection)
        #expect(on.autoAcceptCorrection)
        #expect(on.revision != off.revision)
        guard case .object(let bolus)? = payload(of: "config")["bolus"],
            case .object(let onBolus)? = payload(of: "config-auto-correction")["bolus"]
        else {
            Issue.record("a config has no bolus object")
            return
        }
        #expect(bolus["autoAcceptCorrection"] == nil)
        #expect(onBolus["autoAcceptCorrection"] == .bool(true))
        var p = payload(of: "config-auto-correction")
        guard case .object(var b)? = p["bolus"] else { return }
        b["autoAcceptCorrection"] = .string("yes")
        p["bolus"] = .object(b)
        #expect(refused(message("config", p)))
    }

    /// The one-way notice's mute is written only when on, so a config without it (every config before the
    /// field) reads as not muted, and the watch says when the phone can't hear it.
    @Test func theOneWayNoticeIsShownUnlessTheConfigMutesIt() {
        guard case .message(.config(let shown)) = RemoteMessage.receive(message("config", payload(of: "config"))),
            case .message(.config(let muted)) = RemoteMessage.receive(
                message("config", payload(of: "config-mute-one-way")))
        else {
            Issue.record("a golden config didn't read")
            return
        }
        #expect(!shown.muteOneWayNotice)
        #expect(muted.muteOneWayNotice)
        #expect(muted.revision != shown.revision)
        guard case .object(let bolus)? = payload(of: "config")["bolus"],
            case .object(let mutedBolus)? = payload(of: "config-mute-one-way")["bolus"]
        else {
            Issue.record("a config has no bolus object")
            return
        }
        #expect(bolus["muteOneWayNotice"] == nil)
        #expect(mutedBolus["muteOneWayNotice"] == .bool(true))
        var p = payload(of: "config-mute-one-way")
        guard case .object(var b)? = p["bolus"] else { return }
        b["muteOneWayNotice"] = .int(1)
        p["bolus"] = .object(b)
        #expect(refused(message("config", p)))
    }

    /// The wearer's check is written only when on, so every other remote's config, and any from before it, reads as off.
    @Test func theWearerIsCheckedOnlyIfTheConfigSaysSo() {
        guard case .message(.config(let off)) = RemoteMessage.receive(message("config", payload(of: "config"))),
            case .message(.config(let on)) = RemoteMessage.receive(
                message("config", payload(of: "config-check-wearer"))),
            case .object(let bolus)? = payload(of: "config")["bolus"]
        else {
            Issue.record("a golden config didn't read")
            return
        }
        #expect(!off.checkWearer && on.checkWearer && on.revision != off.revision)
        #expect(bolus["checkWearer"] == nil)
        var p = payload(of: "config-check-wearer")
        guard case .object(var b)? = p["bolus"] else { return }
        b["checkWearer"] = .string("yes")
        p["bolus"] = .object(b)
        #expect(refused(message("config", p)))
    }

    /// Tia mode is written only when on, so a config without it (every config before the field) reads, and
    /// digests, as off. A rounding the watch doesn't know refuses the config.
    @Test func tiaModeIsOffUnlessTheConfigTurnsItOn() {
        guard case .message(.config(let off)) = RemoteMessage.receive(message("config", payload(of: "config"))),
            case .message(.config(let on)) = RemoteMessage.receive(message("config", payload(of: "config-odd-carbs")))
        else {
            Issue.record("a golden config didn't read")
            return
        }
        #expect(off.oddCarbs == nil)
        #expect(on.oddCarbs == .up)
        #expect(on.revision != off.revision)
        #expect(off.revision == GoldenFixtures.config.revision)
        guard case .object(let bolus)? = payload(of: "config")["bolus"],
            case .object(let oddBolus)? = payload(of: "config-odd-carbs")["bolus"]
        else {
            Issue.record("a config has no bolus object")
            return
        }
        #expect(bolus["oddCarbs"] == nil)
        #expect(oddBolus["oddCarbs"] == .string("up"))
        var p = payload(of: "config-odd-carbs")
        guard case .object(var b)? = p["bolus"] else { return }
        b["oddCarbs"] = .string("nearest")
        p["bolus"] = .object(b)
        #expect(refused(message("config", p)))
    }

    @Test func aConfigWithAnImpossibleLayoutIsRefused() {
        var p = payload(of: "config")
        p["screens"] = .object(["order": .array([.string("glance")]), "default": .string("details")])
        #expect(refused(message("config", p)))
        p = payload(of: "config")
        p["chartHours"] = .array([.int(5)])
        #expect(refused(message("config", p)))
        p = payload(of: "config")
        p["details"] = .array([.string("iob"), .string("iob")])
        #expect(refused(message("config", p)))
    }

    @Test func historyMustBeAlignedAndInOrder() {
        // Twice the same time, a reading over the range, and a time before the first.
        for points in [[100, 110], [100, 300 * 1024 + 1001], [300 * 1024 + 100, 110], [-1]] {
            var p = payload(of: "history")
            p["points"] = .array(points.map { .int($0) })
            #expect(refused(message("history", p)), "\(points)")
        }
        var p = payload(of: "history")
        p["base"] = nil
        #expect(refused(message("history", p)))
    }

    @Test func historyIsCappedToTheNewestPoints() {
        let points = (0..<300).map { HistoryPayload.Point(at: GoldenFixtures.now - $0 * 300, mgdl: 100 + $0 % 50) }
        let h = HistoryPayload.newest(points, sentAt: GoldenFixtures.now)
        #expect(h.points.count == WireLimits.maxHistoryPoints)
        #expect(h.points.last?.at == GoldenFixtures.now)
        #expect(h.points == h.points.sorted { $0.at < $1.at })
        #expect(RemoteMessage.receive(RemoteMessage.history(h).wire) == .message(.history(h)))
    }

    /// A whole day's span and the highest reading still fit the watch's 32-bit numbers, and an empty answer reads.
    @Test func historyKeepsItsPointsAtTheEdges() {
        for h in [
            HistoryPayload(
                sentAt: GoldenFixtures.now,
                points: [
                    .init(at: GoldenFixtures.now - 86_400, mgdl: 0),
                    .init(at: GoldenFixtures.now, mgdl: WireLimits.glucose.upperBound)
                ]),
            HistoryPayload(sentAt: GoldenFixtures.now, points: [], after: GoldenFixtures.now - 600)
        ] {
            #expect(RemoteMessage.receive(RemoteMessage.history(h).wire) == .message(.history(h)))
        }
    }

    @Test func tooManyAlertsAreRefused() {
        var p = payload(of: "status")
        let alert = AlertItem(id: "a", title: "t", body: "b", severity: .info, intent: .quiet, dismissable: false).wire
        p["alerts"] = .array(Array(repeating: alert, count: WireLimits.maxListCount + 1))
        #expect(refused(message("status", p)))
    }

    @Test func messagesThatArentAnyVersionAreUnrecognized() {
        #expect(RemoteMessage.receive(.string("hello")) == .unrecognized)
        #expect(RemoteMessage.receive(.object([:])) == .unrecognized)
        #expect(RemoteMessage.receive(.object(["version": .int(0), "kind": .string("status")])) == .unrecognized)
        #expect(RemoteMessage.receive(.object(["version": .string("2")])) == .unrecognized)
        #expect(RemoteMessage.receive(.object(["kind": .string("poll")])) == .unrecognized)
    }

    @Test func aNewerVersionIsReportedNotRead() {
        #expect(RemoteMessage.receive(.object(["version": .int(3), "kind": .string("status")])) == .otherVersion(3))
    }

    @Test func versionTwoWithAnUnknownKindIsMalformed() {
        #expect(refused(message("statusRead", [:])))
        #expect(refused(.object(["version": .int(2), "kind": .string("status")])))
    }

    /// Foundation hides booleans and floats inside NSNumber; the bridge tells them apart.
    @Test func theFoundationBridgeKeepsNumberKinds() throws {
        let bridged = try WireValue(foundation: [
            "b": NSNumber(value: true), "i": NSNumber(value: 42), "d": NSNumber(value: 2.5),
            "l": NSNumber(value: Int64(1_793_534_400)), "f": NSNumber(value: Float(0.5))
        ])
        #expect(
            bridged
                == .object([
                    "b": .bool(true), "i": .int(42), "d": .double(2.5), "l": .int(1_793_534_400), "f": .double(0.5)
                ]))
        #expect(throws: WireValue.ConversionError.self) { try WireValue(foundation: Date()) }
    }

    @Test func canonicalJSONIsStableAndEscaped() throws {
        let value = WireValue.object(["b": .string("a/\"q\"\n"), "a": .array([.int(1), .null]), "c": .object([:])])
        #expect(
            value.canonicalJSON
                == "{\n  \"a\": [\n    1,\n    null\n  ],\n  \"b\": \"a/\\\"q\\\"\\n\",\n  \"c\": {}\n}\n")
        #expect(try WireValue(json: Data(value.canonicalJSON.utf8)) == value)
    }
}
