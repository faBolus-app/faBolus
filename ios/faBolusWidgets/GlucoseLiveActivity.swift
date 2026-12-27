import ActivityKit
import SwiftUI
import StatusContent
import WidgetKit
import faBolusCore
import faBolusDesign

/// The glucose Live Activity: the Lock Screen card in either style, the Dynamic Island, and a small layout
/// for CarPlay and the Apple Watch. A tap outside a button opens the app, but not while a bolus or alert
/// screen is up. Its buttons (the bolus, the
/// alerts, Cancel) send their taps to the app, which decides everything (`LiveActivityPanelView`). Once
/// the system marks the activity stale (its glucose passed the window, or the app stopped updating it),
/// everything greys.
struct GlucoseLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GlucoseActivityAttributes.self) { context in
            let v = LAView(content: context.state, systemStale: context.isStale, now: Date())
            ActivityCard(view: v)
                .activityBackgroundTint(Color(.systemBackground).opacity(0.85))
                .widgetURL(Self.openURL(v))
        } dynamicIsland: { context in
            let v = LAView(content: context.state, systemStale: context.isStale, now: Date())
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 6) {
                        v.ageLine
                        if v.runningBolus != nil {
                            v.bolusLine
                        } else if let chip = v.chips().first {
                            ChipView(chip: chip)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 6) {
                        if let corner = v.topRight {
                            Text(corner).font(.system(size: 15, weight: .bold, design: .rounded))
                        }
                        if let chip = v.chips().dropFirst().first { ChipView(chip: chip) }
                    }
                }
                DynamicIslandExpandedRegion(.center) { v.glucose(size: 34) }
                DynamicIslandExpandedRegion(.bottom) {
                    if let panel = v.activePanel {
                        IslandPanelView(panel: panel)
                    } else {
                        VStack(spacing: 6) {
                            GlucoseCurve(view: v).frame(height: 44)
                            v.idleRow
                        }
                    }
                }
            } compactLeading: {
                CompactLeading(view: v)
            } compactTrailing: {
                CompactTrailing(view: v)
            } minimal: {
                Text(v.glucoseValue).font(.system(.caption, design: .rounded).weight(.bold)).foregroundStyle(
                    v.glucoseColor)
            }
            .widgetURL(Self.openURL(v))
        }
        .supplementalActivityFamilies([.small])
    }

    /// A tap outside a button opens the app, except while a bolus or alert screen is up: a tap that just
    /// misses a step there would open the app (and, locked, ask for Face ID) instead of doing nothing.
    static func openURL(_ view: LAView) -> URL? { view.activePanel == nil ? DeepLink.open : nil }
}

/// The Lock Screen card (and the Mac menu bar's), or the small layout where buttons don't work.
struct ActivityCard: View {
    let view: LAView
    @Environment(\.activityFamily) private var family

    var body: some View {
        if view.content.ended {
            EndedCard(small: family == .small)
        } else if family == .small {
            SmallActivityView(view: view)
        } else {
            LockScreenView(view: view)
        }
    }
}

/// What the card says once faBolus has ended it: iOS allows a Live Activity 8 hours, and starts another only while the
/// app is open. A tap opens it.
struct EndedCard: View {
    var small = false

    var body: some View {
        VStack(alignment: .leading, spacing: small ? 2 : 4) {
            Text("Live Activity ended").font(small ? .caption.weight(.semibold) : .headline)
            Text(small ? "Open faBolus to restart." : "Open faBolus to restart it. iOS ends it after 8 hours.")
                .font(small ? .caption2 : .subheadline).foregroundStyle(.secondary)
        }
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(small ? 8 : 14)
        .accessibilityElement(children: .combine)
    }
}

/// The compact view's leading half, in the Dynamic Island and the left of the Mac's menu-bar pill: the
/// glucose, with ⚠ while a pump alert is open.
struct CompactLeading: View {
    let view: LAView

    var body: some View {
        HStack(spacing: 3) {
            if let alerts = view.content.alerts {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption2)
                    .foregroundStyle(alerts.topCritical ? AppTheme.low : AppTheme.high)
                    .accessibilityLabel("Pump alert")
            }
            // The Mac's menu-bar pill can give this half less room than the number needs: it shrinks to fit
            // rather than end in "…", which would hide digits of the glucose.
            Text(view.glucoseValue).font(.system(.body, design: .rounded).weight(.bold))
                .foregroundStyle(view.glucoseColor).lineLimit(1).minimumScaleFactor(0.5)
        }
    }
}

/// The compact view's trailing half: a Live Activity bolus going or just finished, else the user's choice.
struct CompactTrailing: View {
    let view: LAView

    var body: some View {
        if let status = view.compactStatus {
            // An icon says where the bolus stands, so a short dose never reads as cut-off text.
            HStack(spacing: 2) {
                status.icon.image.font(.caption2)
                Text(status.text).font(.caption.weight(.semibold))
            }
            .foregroundStyle(status.color).lineLimit(1).fixedSize()
        } else {
            Text(view.compactChoice).foregroundStyle(view.glucoseColor).lineLimit(1).minimumScaleFactor(0.4)
        }
    }
}

/// One update as the views show it at `now`.
struct LAView {
    let content: LiveActivityContent
    let systemStale: Bool
    let now: Date
    /// Times count on by themselves, as the Live Activity shows them. Off, they read as of `now`, for
    /// snapshots that must render the same every run.
    var ticking = true

    var snapshot: StatusSnapshot { content.snapshot }

    /// A bolus or alert screen, when one is open: it takes the card's place.
    var activePanel: LiveActivityPanel? {
        guard let panel = content.panel else { return nil }
        if case .idle = panel.view { return nil }
        return panel
    }

    /// A Live Activity bolus's result in a few characters, while it shows; else a bolus going from any
    /// surface, as its dose.
    var compactStatus: (text: String, icon: Mark, color: Color)? {
        if case .result(let r)? = content.panel?.view, let text = r.compact {
            let look = Self.look(r.tone)
            return (text, look.icon, look.color)
        }
        guard let bolus = runningBolus else { return nil }
        return (formatUnits(bolus.units), .own(.bolus), AppTheme.insulin)
    }

    /// A bolus the pump is delivering, from any surface, while its read is recent.
    var runningBolus: RunningBolus? { snapshot.runningBolus(asOf: now) }

    /// "Bolusing 1.20 U" under the glucose, so anyone who can see the card (in a car, on CarPlay) can tell a
    /// bolus is going.
    @ViewBuilder var bolusLine: some View {
        if let bolus = runningBolus {
            Label {
                Text("Bolusing \(formatUnits(bolus.units))")
            } icon: {
                Mark.own(.bolus).image
            }
            .font(.caption.weight(.semibold)).foregroundStyle(AppTheme.insulin).lineLimit(1)
        }
    }

    /// A result's icon and colour for its tone.
    static func look(_ tone: LiveActivityPanel.Result.Tone) -> (icon: Mark, color: Color) {
        switch tone {
        case .working: (.own(.bolus), AppTheme.insulin)
        case .good: (.system("checkmark.circle.fill"), AppTheme.inRange)
        case .caution: (.system("exclamationmark.triangle.fill"), AppTheme.high)
        case .bad: (.system("xmark.circle.fill"), AppTheme.low)
        }
    }

    /// What the user chose to show beside the glucose; nothing for a value past its window.
    var compactChoice: String {
        switch content.layout.compact ?? .arrow {
        case .arrow:
            return arrow.isEmpty ? (chips().first?.value ?? "") : arrow
        case .delta:
            guard !stale, let d = LiveActivityMetrics.delta(snapshot.recent, now: now) else { return "" }
            return "\(d > 0 ? "+" : d < 0 ? "−" : "±")\(snapshot.unit.format(mgdl: abs(d)))"
        case .iob:
            return snapshot.insulinOnBoardIfFresh(asOf: now).map { formatUnits($0) } ?? ""
        }
    }

    /// The card's bottom row, when the app sent controls.
    @ViewBuilder var idleRow: some View {
        if let panel = content.panel, case .idle(let button) = panel.view {
            // The span button changes the chart, so it shows only where there is one.
            IdleRow(
                screen: panel.screen, button: button, alerts: content.alerts,
                spanHours: content.layout.style == .slim ? nil : content.layout.plotRangeHours)
        }
    }

    private var presentation: StatusSnapshot.GlucosePresentation { snapshot.glucosePresentation(asOf: now) }

    /// The system marked it stale, or the glucose has aged past the window since.
    var stale: Bool {
        if systemStale { return true }
        if case .current = presentation { return false }
        return true
    }

    var glucoseValue: String {
        switch presentation {
        case .current(let g), .stale(let g, _): return snapshot.unit.format(mgdl: g.mgdl)
        case .hidden, .none: return "--"
        }
    }

    var arrow: String {
        guard !stale, case .current(let g) = presentation else { return "" }
        return g.trend?.rawValue ?? ""
    }

    var glucoseColor: Color {
        switch presentation {
        case .current(let g): return stale ? AppTheme.stale : AppTheme.glucoseColor(g.mgdl)
        case .stale, .hidden, .none: return AppTheme.stale
        }
    }

    /// A running Exercise or Sleep on any pump, a t:slim's too, while the pump's report still shows it.
    var runningActivity: ControlIQActivity? { snapshot.controlIQActivityIfFresh(asOf: now) }

    /// Whether a Focus or a Shortcut started `runningActivity`, for the mark's wand.
    var activityAutomated: Bool {
        runningActivity != nil && snapshot.controlIQAutomatedIfFresh(asOf: now) == runningActivity
    }

    /// The glucose's age, with the activity mark before it while there is one, its wand for a Focus's or a Shortcut's.
    /// Before, not after: live text takes all the width it is offered, which would push the mark to the card's middle.
    var ageLine: some View {
        HStack(spacing: 4) {
            if let runningActivity {
                ControlIQAutomationMark(activity: runningActivity, automated: activityAutomated, speaksPlain: true)
                    .font(.caption2).overCurve()
            }
            ageText.font(.caption2).foregroundStyle(stale ? .orange : .secondary)
                .background(alignment: .leading) { ageSize.overCurve() }
        }
    }

    /// The age's size with the words it has now. Live text takes all the width it is offered, whatever it says, so this,
    /// never the text itself, tells the curve where to fade.
    private var ageSize: some View {
        (ticking ? snapshot.glucose.map { Text(ageFormat($0.measuredAt).format(now)) } ?? ageText : ageText)
            .font(.caption2).fixedSize().hidden()
    }

    var ageText: Text {
        guard let at = snapshot.glucose?.measuredAt else { return Text("No reading") }
        guard ticking else { return Text(LiveActivityMetrics.shortAge(at, now: now)) }
        return liveAge(at)
    }

    func glucose(size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(glucoseValue).font(.system(size: size, weight: .bold, design: .rounded)).foregroundStyle(glucoseColor)
            if !arrow.isEmpty {
                GlucoseArrow(arrow, size: 20, relativeTo: .title3, beside: size).foregroundStyle(glucoseColor)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stale ? "Glucose \(glucoseValue), stale" : "Glucose \(glucoseValue)")
    }

    var topRight: String? {
        let iob = snapshot.insulinOnBoardIfFresh(asOf: now).map { formatUnits($0) }
        let delta = stale ? nil : LiveActivityMetrics.deltaText(snapshot.recent, unit: snapshot.unit, now: now)
        switch content.layout.topRight {
        case .iobDelta: return [iob, delta].compactMap { $0 }.joined(separator: " · ").nonEmpty
        case .iob: return iob
        case .delta: return delta
        case .tir: return LiveActivityMetrics.timeInRange(snapshot.recent).map { "\($0)% TIR" }
        case .battery: return snapshot.batteryIfFresh(asOf: now).map { "\($0.percent)%" }
        case .reservoir: return snapshot.reservoirText(asOf: now)
        case .none: return nil
        }
    }

    /// The chosen fields besides glucose and, beside a corner, what the corner already shows. A value past its
    /// window shows "—"; the connection field appears only while the pump is down.
    /// - Parameter besideCorner: the view draws the corner (the Curve card, the Dynamic Island); the Chips
    ///   and Slim cards don't, so they leave nothing out.
    func chips(besideCorner: Bool = true) -> [Chip] {
        let shown = content.layout.fields.filter { $0 != .glucose }
        guard besideCorner else { return shown.compactMap(chip) }
        let corner: Set<LiveActivityField> =
            switch content.layout.topRight {
            case .iobDelta: [.iob, .delta]
            case .iob: [.iob]
            case .delta: [.delta]
            case .tir: [.tir]
            case .battery: [.battery]
            case .reservoir: [.reservoir]
            case .none: []
            }
        return shown.filter { !corner.contains($0) }.compactMap(chip)
    }

    private func chip(_ field: LiveActivityField) -> Chip? {
        switch field {
        case .glucose: return nil
        case .iob:
            return Chip(
                icon: .own(.activeInsulin),
                value: snapshot.insulinOnBoardIfFresh(asOf: now).map { formatUnits($0) } ?? "—")
        case .reservoir:
            return Chip(
                icon: .own(.cartridge()),
                value: snapshot.reservoirText(asOf: now) ?? "—")
        case .battery:
            let b = snapshot.batteryIfFresh(asOf: now)
            return Chip(
                icon: .system(b?.isCharging == true ? "battery.100percent.bolt" : "battery.75percent"),
                value: b.map { "\($0.percent)%" } ?? "—")
        case .basal:
            switch snapshot.basalIfFresh(asOf: now) {
            case .suspended: return Chip(icon: .own(.insulinStopped), value: "Stopped")
            case .basalIQSuspended: return Chip(icon: .system("pause.circle"), value: "Basal-IQ")
            case .active(let rate): return Chip(icon: .own(.basal), value: String(format: "%.2f U/h", rate))
            case .tempRate(let rate, _): return Chip(icon: .system("timer"), value: String(format: "%.2f U/h", rate))
            case nil: return Chip(icon: .own(.basal), value: "—")
            }
        case .controlIQ:
            guard let c = snapshot.controlIQIfFresh(asOf: now) else {
                return Chip(icon: .own(.controlIQ(on: true)), value: "—")
            }
            let value =
                !c.isEnabled ? "Off" : c.activity == .sleep ? "Sleep" : c.activity == .exercise ? "Exercise" : "On"
            return Chip(
                icon: c.activity == .sleep ? .system("moon.zzz.fill") : .own(.controlIQ(on: c.isEnabled)), value: value)
        case .lastAutoCorrection:
            guard let at = snapshot.lastAutoCorrection else { return nil }
            return Chip(icon: .system("bolt.circle.fill"), value: LiveActivityMetrics.shortAge(at, now: now))
        case .connection:
            return snapshot.isConnected(asOf: now)
                ? nil : Chip(icon: .system("antenna.radiowaves.left.and.right.slash"), value: "No pump")
        case .delta:
            return Chip(
                icon: .system("arrow.up.arrow.down"),
                value: LiveActivityMetrics.deltaText(snapshot.recent, unit: snapshot.unit, now: now) ?? "—")
        case .tir:
            return Chip(
                icon: .system("chart.bar.fill"),
                value: LiveActivityMetrics.timeInRange(snapshot.recent).map { "\($0)%" } ?? "—")
        case .lastBolus:
            // The watch's details show the last bolus whatever its age: it's history, not a live value.
            return Chip(icon: .own(.bolus), value: snapshot.lastBolus.map { formatUnits($0.value) } ?? "—")
        }
    }
}

/// A picture beside a value: the app's own mark where it has one, so a plain drop means glucose alone, or a system symbol.
enum Mark: Hashable {
    case own(StatusFigure)
    case system(String)

    var image: Image {
        switch self {
        case .own(let figure): return figure.symbol
        case .system(let name): return Image(systemName: name)
        }
    }
}

struct Chip: Hashable {
    let icon: Mark
    let value: String
}

struct ChipView: View {
    let chip: Chip
    var body: some View {
        Label {
            Text(chip.value)
        } icon: {
            chip.icon.image
        }
        .font(.caption2.weight(.semibold)).labelStyle(.titleAndIcon).lineLimit(1)
    }
}

struct LockScreenView: View {
    let view: LAView

    var body: some View {
        if let panel = view.activePanel {
            PanelScreenView(panel: panel, glucose: view).padding(10)
        } else {
            switch view.content.layout.style {
            case .fullBleed: fullBleed
            case .classic: classic
            case .slim: slim
            }
        }
    }

    private var fullBleed: some View {
        ZStack(alignment: .topLeading) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    view.glucose(size: 34).overCurve()
                    view.ageLine
                    view.bolusLine.overCurve()
                }
                Spacer()
                if let corner = view.topRight {
                    Text(corner).font(.system(size: 15, weight: .bold, design: .rounded)).overCurve()
                }
            }
            VStack {
                Spacer()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        ForEach(view.chips(), id: \.self) { ChipView(chip: $0).overCurve() }
                        Spacer()
                    }
                    view.idleRow
                }
            }
        }
        .backgroundPreferenceValue(TextOverCurve.self) { frames in
            GeometryReader { geo in
                // Above the bottom row, when there is one, so the curve doesn't run under its buttons.
                GlucoseCurve(view: view).padding(.top, 30).padding(.bottom, view.content.panel == nil ? 0 : 30)
                    .mask {
                        // The curve fades where it runs behind text, so a high or a low never crosses it yet
                        // still shows: a soft-edged, three-quarter hole just around each piece of text. It keeps to the
                        // text, so a curve that only passes near keeps its color.
                        ZStack(alignment: .topLeading) {
                            Rectangle()
                            ForEach(frames.indices, id: \.self) { i in
                                let r = geo[frames[i]].insetBy(dx: -2, dy: 0)
                                RoundedRectangle(cornerRadius: 6).frame(width: r.width, height: r.height)
                                    .position(x: r.midX, y: r.midY)
                            }
                            .opacity(0.75).blur(radius: 2).blendMode(.destinationOut)
                        }
                        .compositingGroup()
                    }
            }
        }
        .padding(12)
        .frame(height: 156)
        .opacity(view.stale ? 0.7 : 1)
    }

    private var slim: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                view.glucose(size: 28)
                view.ageLine
                Spacer()
                if view.runningBolus != nil {
                    view.bolusLine
                } else {
                    ForEach(view.chips(besideCorner: false).prefix(2), id: \.self) { ChipView(chip: $0) }
                }
            }
            view.idleRow
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .opacity(view.stale ? 0.7 : 1)
    }

    private var classic: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    view.glucose(size: 40)
                    view.ageLine
                    view.bolusLine
                }
                Spacer()
                // Two rows at most, so the bottom row still fits in the Lock Screen's 160 points.
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                    ForEach(view.chips(besideCorner: false).prefix(4), id: \.self) { ChipView(chip: $0) }
                }
                .frame(maxWidth: 190)
            }
            Sparkline(
                points: view.snapshot.recent, stale: view.stale, floor: view.snapshot.plotBounds.floor,
                ceiling: view.snapshot.plotBounds.ceiling, style: view.snapshot.plotStyle ?? .default
            )
            .frame(height: 30)
            view.idleRow
        }
        .padding(12)
        .opacity(view.stale ? 0.7 : 1)
    }
}

/// The zone-coloured glucose curve over the layout's span, with the chosen axis lines, ticks and range lines.
struct GlucoseCurve: View {
    let view: LAView

    var body: some View {
        let layout = view.content.layout
        let points = view.snapshot.recent
        Canvas { context, size in
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            let bounds = view.snapshot.plotBounds
            let style = view.snapshot.plotStyle ?? .default
            let end = view.now
            let start = end.addingTimeInterval(-Double(max(layout.plotRangeHours, 1)) * 3600)
            func x(_ t: Date) -> CGFloat {
                size.width * CGFloat(t.timeIntervalSince(start) / end.timeIntervalSince(start))
            }
            func y(_ mgdl: Double) -> CGFloat {
                GlucoseLine.y(mgdl, height: size.height, floor: bounds.floor, ceiling: bounds.ceiling, lineWidth: 2.5)
            }
            if layout.showRangeLines {
                for v in [GlucoseThresholds.low, GlucoseThresholds.high] {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y(Double(v))))
                    line.addLine(to: CGPoint(x: size.width, y: y(Double(v))))
                    context.stroke(
                        line, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            if layout.showXAxisLine {
                let base = y(Double(bounds.floor))
                context.stroke(
                    Path { $0.addLines([CGPoint(x: 0, y: base), CGPoint(x: size.width, y: base)]) },
                    with: .color(.secondary))
            }
            if layout.showYAxisLine {
                context.stroke(Path { $0.addLines([.zero, CGPoint(x: 0, y: size.height)]) }, with: .color(.secondary))
            }
            if layout.showXAxisTicks {
                for h in 0...max(layout.plotRangeHours, 1) {
                    let tx = x(start.addingTimeInterval(Double(h) * 3600))
                    let base = y(Double(bounds.floor))
                    context.stroke(
                        Path { $0.addLines([CGPoint(x: tx, y: base - 4), CGPoint(x: tx, y: base)]) },
                        with: .color(.secondary))
                }
            }
            if layout.showYAxisTicks {
                for v in [GlucoseThresholds.low, GlucoseThresholds.high] {
                    context.stroke(
                        Path { $0.addLines([CGPoint(x: 0, y: y(Double(v))), CGPoint(x: 4, y: y(Double(v)))]) },
                        with: .color(.secondary))
                }
            }
            GlucoseLine.draw(
                points, in: context, size: size, floor: bounds.floor, ceiling: bounds.ceiling, style: style,
                stale: view.stale, lineWidth: 2.5, x: x)
        }
        .accessibilityHidden(true)
    }
}

/// The recent readings coloured by zone, as the Curve card draws them: low, in range, high. A stale
/// reading is grey, never a current colour. Drawn in the phone's plot range and style (`GlucoseLine`).
struct Sparkline: View {
    let points: [StatusSnapshot.Point]
    var stale = false
    let floor: Int
    let ceiling: Int
    var style: GlucosePlotStyle = .default

    var body: some View {
        Canvas { context, size in
            guard points.count > 1 else {
                context.draw(
                    Text("no recent data").font(.caption2).foregroundStyle(.secondary),
                    at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            let t0 = points.first?.t.timeIntervalSinceReferenceDate ?? 0
            let span = max(1, (points.last?.t.timeIntervalSinceReferenceDate ?? t0) - t0)
            GlucoseLine.draw(
                points, in: context, size: size, floor: floor, ceiling: ceiling, style: style, stale: stale,
                lineWidth: 2
            ) { t in
                size.width * CGFloat((t.timeIntervalSinceReferenceDate - t0) / span)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The small charts' glucose plot, in the phone's plot style (`GlucosePlotStyle`), zone-coloured or grey when
/// stale. Dots are a dot per reading. A line's segment takes the colour of the reading it ends at, and no
/// segment joins readings a gap parts (`GlucosePlotScale.maxLineGap`). A reading past the plot's ceiling or
/// floor is drawn at that edge, at its own time (`GlucosePlotScale.placement`), marked so it never reads as
/// a reading at the edge: a hollow ring among dots, a dotted segment in a line.
enum GlucoseLine {
    private struct Vertex {
        let t: Date
        let point: CGPoint
        let isCapped: Bool
        let color: Color
    }

    private static func dotRadius(_ lineWidth: CGFloat) -> CGFloat { lineWidth * 0.7 }
    private static func ringRadius(_ lineWidth: CGFloat) -> CGFloat { lineWidth * 0.8 }
    private static func ringWidth(_ lineWidth: CGFloat) -> CGFloat { lineWidth * 0.45 }

    /// The height of a value on the plot. The ceiling and floor sit a ring's size inside the view, so neither a
    /// ring nor a line along an edge is cut by the view's clip.
    static func y(_ mgdl: Double, height: CGFloat, floor: Int, ceiling: Int, lineWidth: CGFloat) -> CGFloat {
        let inset = min(ringRadius(lineWidth) + ringWidth(lineWidth) / 2, height / 4)
        let fraction = (mgdl - Double(floor)) / Double(max(ceiling - floor, 1))
        return inset + (height - 2 * inset) * CGFloat(1 - fraction)
    }

    static func draw(
        _ points: [StatusSnapshot.Point], in context: GraphicsContext, size: CGSize, floor: Int, ceiling: Int,
        style: GlucosePlotStyle, stale: Bool, lineWidth: CGFloat, x: (Date) -> CGFloat
    ) {
        let vertices = points.map { p in
            let at = GlucosePlotScale.placement(p.mgdl, floor: floor, ceiling: ceiling)
            let y = y(
                Double(at.mgdl), height: size.height, floor: floor, ceiling: ceiling, lineWidth: lineWidth)
            return Vertex(
                t: p.t, point: CGPoint(x: x(p.t), y: y), isCapped: at.isCapped,
                color: stale ? AppTheme.stale : AppTheme.glucoseColor(p.mgdl))
        }
        switch style {
        case .dots: drawDots(vertices, in: context, lineWidth: lineWidth)
        case .line: drawLine(vertices, in: context, lineWidth: lineWidth)
        }
    }

    private static func drawDots(_ vertices: [Vertex], in context: GraphicsContext, lineWidth: CGFloat) {
        for v in vertices {
            let r = v.isCapped ? ringRadius(lineWidth) : dotRadius(lineWidth)
            let circle = Path(ellipseIn: CGRect(x: v.point.x - r, y: v.point.y - r, width: r * 2, height: r * 2))
            if v.isCapped {
                context.stroke(circle, with: .color(v.color), lineWidth: ringWidth(lineWidth))
            } else {
                context.fill(circle, with: .color(v.color))
            }
        }
    }

    private static func drawLine(_ vertices: [Vertex], in context: GraphicsContext, lineWidth: CGFloat) {
        // Round dots a little more than a line's width apart. Each segment is stroked on its own (it has its own
        // colour), so the dots' phase carries over from one to the next to keep them evenly spaced.
        let gap = lineWidth * 2
        var phase: CGFloat = 0
        var joined = Array(repeating: false, count: vertices.count)
        for (i, (a, b)) in zip(vertices, vertices.dropFirst()).enumerated() {
            guard b.t.timeIntervalSince(a.t) <= GlucosePlotScale.maxLineGap else {
                phase = 0
                continue
            }
            joined[i] = true
            joined[i + 1] = true
            let segment = Path { $0.addLines([a.point, b.point]) }
            guard a.isCapped || b.isCapped else {
                context.stroke(
                    segment, with: .color(b.color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                phase = 0
                continue
            }
            context.stroke(
                segment, with: .color(b.color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [0, gap], dashPhase: phase))
            let length = hypot(b.point.x - a.point.x, b.point.y - a.point.y)
            phase = (phase + length).truncatingRemainder(dividingBy: gap)
        }
        // A reading no segment reaches is still drawn, as a dot.
        drawDots(zip(vertices, joined).filter { !$0.1 }.map(\.0), in: context, lineWidth: lineWidth)
    }
}

/// Where each piece of text over the Curve card's curve sits, so the curve can fade behind it.
private struct TextOverCurve: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Marks text the Curve card's curve fades behind.
    nonisolated fileprivate func overCurve() -> some View {
        anchorPreference(key: TextOverCurve.self, value: .bounds) { [$0] }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// A reading's age that counts on by itself in whole minutes ("4 min ago"), never seconds: a seconds count
/// on the Lock Screen or CarPlay reads as busier than the reading is.
func liveAge(_ at: Date) -> Text {
    Text(.currentDate, format: ageFormat(at))
}

private func ageFormat(_ at: Date) -> SystemFormatStyle.DateReference {
    .reference(to: at, allowedFields: [.day, .hour, .minute], maxFieldCount: 1)
}
