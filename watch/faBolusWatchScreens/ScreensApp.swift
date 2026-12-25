import RemoteClient
import RemoteProtocol
import StatusContent
import SwiftUI
import WatchContent
import WidgetKit
import faBolusCore

/// Shows one screen of the watch app in the state it is launched with, for scripts/watch-screens.sh to photograph. It has
/// the app's own views and logic, over a phone that says what the state needs. Never part of the watch app.
@main
struct ScreensApp: App {
    @State private var script = Script(introSeen: ScreensApp.state != "intro")
    static let state = ProcessInfo.processInfo.environment["SCREEN"] ?? "glance"

    var body: some Scene {
        WindowGroup {
            Group {
                if let age = FaceGallery.ages[Self.state] {
                    FaceGallery(age: age)
                } else {
                    RootView(flow: script.flow).task { await States.show(Self.state, script) }
                }
            }
            .environment(\.dynamicTypeSize, Self.size)
        }
    }

    private static var size: DynamicTypeSize {
        (ProcessInfo.processInfo.environment["LARGE_TEXT"] ?? "").isEmpty ? .large : .accessibility2
    }
}

/// What the phone says and what the user does to reach each state. scripts/watch-screens.sh lists the same names.
@MainActor
enum States {
    private static let alarm = Script.alert(
        "alarm", "Low glucose", .critical, [.acknowledge], body: "Glucose is 52 mg/dL. Eat something now.")
    private static let pumpAlert = Script.alert(
        "pump", "Pump: cartridge low", .warning, clear: true, body: "The pump has 18 units left.")
    private static let meal = Script.alert(
        "meal", "Did you eat?", .info, [.bolus, .dismiss], body: "Glucose has risen for 40 minutes with no bolus.")

    static func show(_ state: String, _ s: Script) async {
        switch state {
        case "waiting": s.flow.looking(true)
        case "kept":
            s.age = 240
            s.hear(kept: true)
            s.flow.looking(true)
        case "glance": s.live()
        case "glance-low":
            (s.mgdl, s.trend) = (62, .downDown)
            s.live()
        case "glance-old":
            s.age = 11 * 60
            s.live()
        case "glance-gone":
            s.mgdl = nil
            s.live()
        case "glance-suspended":
            s.basal = .suspended
            s.live()
        case "glance-off":
            s.bolusEnabled = false
            s.live()
        case "glance-readonly":
            s.readOnly = true
            s.live()
        case "glance-away":
            s.live()
            s.quiet()
        case "glance-dexcom", "glance-dexcom-old":
            s.age = 40 * 60
            s.live()
            s.quiet()
            s.ownReading(171, age: state == "glance-dexcom" ? 130 : 12 * 60)
        case "glance-dexcom-refused":
            s.age = 11 * 60
            s.live()
            s.quiet()
            s.flow.ownReadingProblem = "Dexcom refused the sign-in"
        case "glance-delivering":
            (s.mgdl, s.trend) = (262, .up)
            s.active = ActiveBolus(requestedMilliunits: 4500, deliveredMilliunits: nil, startedAt: Script.now - 20)
            s.block = .bolusInProgress
            s.live()
        case "glance-review":
            (s.noPumpScreen, s.block, s.reviewable) = (true, .outcomeUnknown, true)
            s.live()
        case "glucose":
            s.screens = [.glucose]
            s.live()
        case "no-passcode":
            s.wearer.isPossible = false
            s.checksWearer = true
            s.live()
            s.flow.pressStart()
        case "bolus-only":
            s.screens = [.bolusOnly]
            s.live()
        case "alerts-none":
            s.screens = [.alerts]
            s.live()
        case "alerts":
            s.screens = [.alerts]
            s.alerts = [alarm, pumpAlert, meal].map { alert in
                var quiet = alert
                quiet.intent = .quiet
                return quiet
            }
            s.live()
        case "history":
            s.screens = [.history]
            s.live()
            s.history()
        case "history-day":
            s.screens = [.history]
            s.live()
            s.history()
            for _ in 0..<3 { s.flow.nextChartHours() }
        case "details":
            s.screens = [.details]
            s.live()
        case "card-alarm", "card-pump", "card-meal":
            s.alerts = [["card-alarm": alarm, "card-pump": pumpAlert][state] ?? meal]
            s.live()
        case "banner-note":
            s.alerts = [pumpAlert]
            s.live()
            s.phone.connect(false)
            try? await Task.sleep(for: .seconds(1.2))
            s.flow.pressCard()
        case "banner-warning":
            s.active = ActiveBolus(requestedMilliunits: 4500, deliveredMilliunits: nil, startedAt: Script.now - 20)
            s.block = .bolusInProgress
            s.live()
            s.quiet()
            s.flow.pressCancel()
        default: await bolus(state, s)
        }
    }

    /// The states of a bolus being entered, and what became of one sent.
    private static func bolus(_ state: String, _ s: Script) async {
        if state == "units" || state == "confirm-units" { s.mode = .units }
        if state == "question" || state == "question-changed" || state == "confirm-corrected"
            || state == "confirm-asked"
        {
            s.mgdl = 240
        }
        if state == "question-reduced" { s.mgdl = 82 }
        if state == "question-old" { (s.mgdl, s.age) = (190, 9 * 60) }
        if state == "entry-suspended" { s.basal = .suspended }
        if state.hasPrefix("extend") || state == "confirm-extended" {
            (s.noPumpScreen, s.offer) = (true, ExtendedBolusOffer(longestSeconds: 8 * 3600, stepMilliunits: 50))
        }
        s.checksWearer = state == "checking" || state == "not-you"
        if state == "review" { (s.noPumpScreen, s.block, s.reviewable) = (true, .outcomeUnknown, true) }
        s.live()
        s.flow.pressStart()
        if state == "review" {
            try? await Task.sleep(for: .seconds(0.3))
            return s.review()
        }
        guard state != "intro", state != "entry-empty" else { return }
        s.enter(9)
        guard state != "entry", state != "units", state != "entry-suspended" else { return }
        s.flow.goOn()
        if state == "question-changed" {
            s.mgdl = 262
            s.hear()
        }
        guard !state.hasPrefix("question") else { return }
        if s.flow.step == .question { s.flow.answer(yes: true) }
        switch state {
        case "confirm-turning", "confirm-corrected": return await s.turnPartly()
        case "confirm", "confirm-units": return
        case "extend": return s.flow.openExtend()
        case "confirm-extended":
            s.flow.openExtend()
            return s.flow.extend(s.flow.extendStart)
        case "expired":
            s.block = .pumpNotConnected
            return s.hear()
        case "checking", "not-you": s.wearer.says = state == "checking" ? nil : false
        default: break
        }
        await s.confirm()
        switch state {
        case "sending", "checking", "not-you": break
        case "delivered": s.outcome(.delivered, delivered: s.client.sent?.requestedMilliunits)
        case "refused": s.outcome(.refused, "The pump is changing its cartridge.")
        case "asks":
            s.outcome(.failed, "This and the last hour's boluses come to 14 U. Bolus anyway?", asks: [.maxHourlyBolus])
        case "confirm-asked":
            s.outcome(.failed, "The pump is low on insulin. Bolus anyway?", asks: [.lowInsulin, .maxHourlyBolus])
            s.flow.confirmAgain()
        case "unknown": s.outcome(.unknown, "The connection to the pump dropped while this bolus was starting.")
        default: break
        }
    }
}

/// The complications at one age of what they show, at about the sizes a watch face gives them.
struct FaceGallery: View {
    let age: TimeInterval

    static let ages: [String: TimeInterval] = [
        "face-current": 60, "face-old": 11 * 60, "face-gone": 45 * 60, "face-dexcom": 45 * 60
    ]

    var body: some View {
        let entry = Self.entry(age)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Group {
                    GlucoseFaceView(entry: entry, family: .accessoryCircular)
                    ForEach(FaceValue.allCases, id: \.self) {
                        ValueFaceView(value: $0, entry: entry, family: .accessoryCircular)
                    }
                }
                .frame(width: 36, height: 36).clipShape(.circle)
            }
            GlucoseFaceView(entry: entry, family: .accessoryRectangular).frame(width: 140, height: 50)
            ChartFaceView(entry: entry).frame(width: 150, height: 54)
            GlucoseFaceView(entry: entry, family: .accessoryInline)
        }
    }

    private static func entry(_ age: TimeInterval) -> FaceEntry {
        let now = Date()
        var snapshot = StatusSnapshot.placeholder(now: now.addingTimeInterval(-age))
        snapshot.freshness.glucoseHideAfter = 30 * 60
        guard ScreensApp.state == "face-dexcom" else { return FaceEntry(date: now, snapshot: snapshot) }
        let own = OwnReading(
            mgdl: 171, trend: .rising, measuredAt: now.addingTimeInterval(-130),
            receivedAt: now.addingTimeInterval(-100))
        return FaceEntry(date: now, snapshot: OwnReading.fill(snapshot, with: own, at: now))
    }
}
