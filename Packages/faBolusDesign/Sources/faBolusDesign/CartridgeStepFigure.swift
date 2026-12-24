import SwiftUI

/// What a step of a Mobi's cartridge change looks like, as a short loop. The screen's words say the step. Nothing here
/// follows the real pump, so it shows no amount and no progress.
public enum CartridgeStepFigure: CaseIterable, Sendable {
    /// The used cartridge turns counterclockwise, seen from the tubing's end, and comes off.
    case removeCartridge
    /// The filled one goes on and turns clockwise.
    case insertCartridge
    /// The tubing screws on to the cartridge's connector, clockwise.
    case connectTubing
    /// A finger holds the button, and insulin runs through the tubing.
    case holdButton
    /// Drops, off the body, where each kind of set has them: from the needle of a set that its tubing is already on, or
    /// from the connector of separate tubing.
    case checkDrops
    /// The new infusion set goes on the body, then the tubing's connector pushes into its side.
    case placeSet
    /// A set whose tubing is already on it goes on the body in one piece.
    case placeJoinedSet
    /// A little insulin goes through the cannula under the skin.
    case fillCannula

    /// Seconds for one loop, its rest included.
    var seconds: Double {
        switch self {
        case .removeCartridge, .insertCartridge, .connectTubing, .placeSet, .placeJoinedSet: 4
        case .holdButton, .checkDrops, .fillCannula: 3
        }
    }

    /// The moment that says the most by itself, shown where motion is reduced.
    var still: Double {
        switch self {
        case .removeCartridge: 0.4
        case .insertCartridge: 0.42
        case .connectTubing: 0.5
        case .holdButton: 0.62
        case .checkDrops: 0.6
        case .placeSet, .placeJoinedSet: 0.3
        case .fillCannula: 0.6
        }
    }

    /// What's under the picture where it shows two kinds of set, from left to right.
    var captions: [String] {
        self == .checkDrops ? ["From the set’s needle", "From the tubing’s connector"] : []
    }
}

extension EnvironmentValues {
    /// Shows the cartridge steps' still pictures, as Reduce Motion does: for a screen's snapshot test.
    @Entry public var cartridgeStepsStandStill = false
}

/// Draws a step in the room it's given, in light and dark, or several in turn where one screen covers them. It stands
/// still while the app isn't in front. With Reduce Motion it's a still picture, or one for each step, side by side.
/// VoiceOver passes over the picture and reads its captions.
public struct CartridgeStepPicture: View {
    let figures: [CartridgeStepFigure]

    public init(_ figures: CartridgeStepFigure...) { self.figures = figures }

    // Another step is another loop, from its beginning.
    public var body: some View { StepLoop(figures: figures).id(figures) }

    /// Which figure shows after so many seconds, and how far through its loop it is.
    nonisolated static func moment(
        of figures: [CartridgeStepFigure], after seconds: Double
    ) -> (figure: CartridgeStepFigure, time: Double)? {
        let all = figures.map(\.seconds).reduce(0, +)
        guard all > 0 else { return nil }
        // A clock set back gives less than nothing.
        var left = max(0, seconds).truncatingRemainder(dividingBy: all)
        for figure in figures {
            if left < figure.seconds { return (figure, left / figure.seconds) }
            left -= figure.seconds
        }
        return figures.first.map { ($0, 0) }
    }
}

private struct StepLoop: View {
    let figures: [CartridgeStepFigure]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cartridgeStepsStandStill) private var standsStill
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var start = Date.now

    var body: some View {
        if reduceMotion || standsStill {
            HStack(alignment: .top, spacing: 0) {
                ForEach(figures, id: \.self) { picture($0, $0.still) }
            }
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: scenePhase != .active)) { timeline in
                let passed = timeline.date.timeIntervalSince(start)
                if let now = CartridgeStepPicture.moment(of: figures, after: passed) { picture(now.figure, now.time) }
            }
        }
    }

    private func picture(_ figure: CartridgeStepFigure, _ time: Double) -> some View {
        VStack(spacing: 4) {
            StepCanvas(figure: figure, time: time, isDark: colorScheme == .dark)
                .aspectRatio(StepCanvas.size.width / StepCanvas.size.height, contentMode: .fit)
                .accessibilityHidden(true)
            if !figure.captions.isEmpty {
                // Real text, so that it grows with the text size and VoiceOver reads it.
                HStack(alignment: .top, spacing: 12) {
                    ForEach(figure.captions, id: \.self) { Text($0).frame(maxWidth: .infinity) }
                }
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                // Never cut short: the picture gives way first. Past this size "connector" is wider than its half.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One moment of a step, `time` being 0 to 1 through its loop.
struct StepCanvas: View {
    nonisolated static let size = CGSize(width: 360, height: 230)
    let figure: CartridgeStepFigure
    let time: Double
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / Self.size.width, size.height / Self.size.height)
            context.translateBy(
                x: (size.width - Self.size.width * scale) / 2, y: (size.height - Self.size.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            StepDrawing(time: time, look: StepLook(isDark: isDark)).draw(figure, in: context)
        }
    }
}

// MARK: Colors

private struct Tone {
    var r, g, b: Double
    func lit(_ k: Double) -> Color { Color(red: min(r * k, 1), green: min(g * k, 1), blue: min(b * k, 1)) }
    var color: Color { lit(1) }
}

private struct StepLook {
    let isDark: Bool
    var body: Tone { isDark ? Tone(r: 0.36, g: 0.38, b: 0.47) : Tone(r: 0.22, g: 0.23, b: 0.30) }
    var clear: Tone { isDark ? Tone(r: 0.72, g: 0.76, b: 0.90) : Tone(r: 0.76, g: 0.80, b: 0.92) }
    var insulin: Tone { isDark ? Tone(r: 0.55, g: 0.60, b: 1.0) : Tone(r: 0.40, g: 0.46, b: 0.95) }
    var button: Tone { isDark ? Tone(r: 0.62, g: 0.65, b: 0.76) : Tone(r: 0.52, g: 0.55, b: 0.66) }
    var plug: Tone { isDark ? Tone(r: 0.80, g: 0.83, b: 0.93) : Tone(r: 0.80, g: 0.83, b: 0.92) }
    var tube: Color { isDark ? Color(white: 0.62) : Color(white: 0.70) }
    var skin: Color { isDark ? Color(white: 0.24) : Color(white: 0.91) }
    var skinEdge: Color { isDark ? Color(white: 0.42) : Color(white: 0.74) }
    var finger: Color { isDark ? Color(white: 0.52) : Color(white: 0.80) }
    var pad: Color { isDark ? Color(white: 0.78) : .white }
    var shadow: Color { .black.opacity(isDark ? 0.35 : 0.10) }
    var arrow: Color { isDark ? Color(red: 1, green: 0.72, blue: 0.30) : Color(red: 0.93, green: 0.52, blue: 0.05) }
}

// MARK: A little solid geometry

/// x to the pump's right, y toward the tubing, z out of its curved side, in millimeters from the pump's middle.
private struct Point3 {
    var x, y, z: Double
}

private struct Camera {
    var yaw, pitch, scale: Double
    var middle: CGPoint

    /// Where a point lands, and how near it is.
    func see(_ p: Point3) -> (at: CGPoint, near: Double) {
        let x = p.x * cos(yaw) + p.z * sin(yaw), z = p.z * cos(yaw) - p.x * sin(yaw)
        return (
            CGPoint(x: middle.x + x * scale, y: middle.y - (p.y * cos(pitch) - z * sin(pitch)) * scale),
            p.y * sin(pitch) + z * cos(pitch)
        )
    }
}

/// An outline seen from the tubing's end (x across, y out of the curved side), pulled along the pump's length.
private struct Solid {
    var outline: [CGPoint]
    /// Along the length: how far, and how large the outline is there.
    var rings: [(y: Double, size: Double)]
    var middle: CGPoint
    /// Turned around this line, by this angle: with the used cartridge's turn, its wide side comes out of the curved side.
    var axis = CGPoint.zero
    var turn = 0.0
    var lift = 0.0

    func corners(_ ring: Int) -> [Point3] {
        outline.map { p in
            let x = middle.x + (p.x - middle.x) * rings[ring].size - axis.x
            let z = middle.y + (p.y - middle.y) * rings[ring].size - axis.y
            return Point3(
                x: axis.x + x * cos(turn) + z * sin(turn), y: rings[ring].y + lift,
                z: axis.y + z * cos(turn) - x * sin(turn))
        }
    }
}

/// The parts of a Mobi, in simple shapes of its published size (37 x 51 x 14 mm).
private enum Shapes {
    static let half = CGSize(width: 18.5, height: 7)
    static let length = 25.5
    /// Where the cartridge starts, from the pump's middle.
    static let seat = 2.0
    /// The barrel's middle, which the cartridge turns around.
    static let barrel = CGPoint(x: 9, y: 0)
    static let reach = 12.6

    /// A slab flat on its back and round at its front's long edges, from `left` to `right`.
    static func slab(_ left: Double, _ right: Double, roundLeft: Bool, roundRight: Bool) -> [CGPoint] {
        var out: [CGPoint] = []
        func corner(_ x: Double, _ z: Double, _ r: Double, _ from: Double) {
            for i in 0...8 {
                let a = (from + Double(i) * 90 / 8) * .pi / 180
                out.append(CGPoint(x: x + r * cos(a), y: z + r * sin(a)))
            }
        }
        let h = half.height
        let front = 6.5, back = 1.2
        // Around from the back's right corner.
        if roundRight {
            corner(right - back, -h + back, back, -90)
            corner(right - front, h - front, front, 0)
        } else {
            out += seam(from: -h, to: h)
        }
        if roundLeft {
            corner(left + front, h - front, front, 90)
            corner(left + back, -h + back, back, 180)
        } else {
            out += seam(from: h, to: -h)
        }
        return out
    }

    /// The curve between the pump and the cartridge, round about the barrel so that it can turn.
    static func seam(from: Double, to: Double) -> [CGPoint] {
        (0...8).map { i in
            let z = from + (to - from) * Double(i) / 8
            return CGPoint(x: barrel.x - (reach * reach - z * z).squareRoot(), y: z)
        }
    }

    static func round(_ middle: CGPoint, _ rx: Double, _ rz: Double) -> [CGPoint] {
        (0..<28).map { i in
            let a = Double(i) / 28 * 2 * .pi
            return CGPoint(x: middle.x + rx * cos(a), y: middle.y + rz * sin(a))
        }
    }

    static var lower: Solid {
        Solid(
            outline: slab(-half.width, half.width, roundLeft: true, roundRight: true),
            rings: [(-length, 0.86), (-length + 0.8, 0.94), (-length + 2.4, 1), (seat, 1)], middle: CGPoint(x: 0, y: -1)
        )
    }
    static var upper: Solid {
        Solid(
            outline: slab(-half.width, 0, roundLeft: true, roundRight: false),
            rings: [(seat, 1), (length - 2.4, 1), (length - 0.8, 0.95), (length, 0.88)], middle: CGPoint(x: -4, y: -1))
    }
    static func cartridge(_ rings: [(y: Double, size: Double)], turn: Double, lift: Double) -> Solid {
        Solid(
            outline: slab(0, half.width, roundLeft: false, roundRight: true), rings: rings,
            middle: CGPoint(x: 7, y: -0.5),
            axis: barrel, turn: turn, lift: lift)
    }
    static func rod(_ radius: Double, _ rings: [(y: Double, size: Double)], lift: Double, turn: Double = 0) -> Solid {
        Solid(
            outline: round(barrel, radius, radius), rings: rings, middle: barrel, axis: barrel, turn: turn, lift: lift)
    }
}

// MARK: The steps

private struct StepDrawing {
    let time: Double
    let look: StepLook

    /// 0 before `from`, 1 after `to`, and gently between.
    func part(_ from: Double, _ to: Double) -> Double {
        let t = min(max((time - from) / (to - from), 0), 1)
        return t * t * (3 - 2 * t)
    }

    func draw(_ figure: CartridgeStepFigure, in context: GraphicsContext) {
        switch figure {
        case .removeCartridge: swap(context, isNew: false)
        case .insertCartridge: swap(context, isNew: true)
        case .connectTubing: connect(context)
        case .holdButton: hold(context)
        case .checkDrops: drops(context)
        case .placeSet: place(context, isJoined: false)
        case .placeJoinedSet: place(context, isJoined: true)
        case .fillCannula: cannula(context)
        }
    }

    // MARK: Solids

    private func fill(_ context: GraphicsContext, _ solid: Solid, _ tone: Tone, _ camera: Camera) {
        let rings = solid.rings.indices.map(solid.corners)
        var faces: [(near: Double, path: Path, light: Double)] = []
        func add(_ corners: [Point3], light known: Double? = nil) {
            let a = corners[0], b = corners[1], c = corners[2]
            let u = Point3(x: b.x - a.x, y: b.y - a.y, z: b.z - a.z),
                v = Point3(x: c.x - a.x, y: c.y - a.y, z: c.z - a.z)
            var n = Point3(x: u.y * v.z - u.z * v.y, y: u.z * v.x - u.x * v.z, z: u.x * v.y - u.y * v.x)
            let size = max((n.x * n.x + n.y * n.y + n.z * n.z).squareRoot(), 1e-9)
            n = Point3(x: n.x / size, y: n.y / size, z: n.z / size)
            let facing = camera.see(n).near
            guard facing > 0 else { return }
            let seen = corners.map(camera.see)
            var path = Path()
            path.addLines(seen.map(\.at))
            path.closeSubpath()
            let light = 0.72 + 0.34 * max(0, n.x * 0.25 + n.y * 0.62 + n.z * 0.74)
            faces.append((seen.map(\.near).reduce(0, +) / Double(seen.count), path, light))
        }
        for i in rings.indices.dropLast() {
            for j in solid.outline.indices {
                let k = (j + 1) % solid.outline.count
                // Two of the same corner make no face.
                guard hypot(solid.outline[j].x - solid.outline[k].x, solid.outline[j].y - solid.outline[k].y) > 1e-6
                else {
                    continue
                }
                add([rings[i][k], rings[i][j], rings[i + 1][j], rings[i + 1][k]])
            }
        }
        for face in faces.sorted(by: { $0.near < $1.near }) {
            let shading = GraphicsContext.Shading.color(tone.lit(face.light))
            context.fill(face.path, with: shading)
            context.stroke(face.path, with: shading, style: StrokeStyle(lineWidth: 0.7, lineJoin: .round))
        }
        // The end that faces us goes on last.
        let above = camera.pitch > 0
        let end = rings[above ? rings.count - 1 : 0].map { camera.see($0).at }
        var cap = Path()
        cap.addLines(end)
        cap.closeSubpath()
        context.fill(cap, with: .color(tone.lit(above ? 1.16 : 0.80)))
        context.stroke(
            cap, with: .color(tone.lit(above ? 1.16 : 0.80)), style: StrokeStyle(lineWidth: 0.7, lineJoin: .round))
    }

    private func cartridge(
        _ context: GraphicsContext, _ camera: Camera, turn: Double, lift: Double, isFull: Bool, opacity: Double = 1
    ) {
        var context = context
        context.opacity = opacity
        let bottom = Shapes.seat, top = Shapes.length, plunger = isFull ? bottom + 5.5 : top - 6.5
        let below = camera.pitch < 0
        func base(_ context: GraphicsContext) {
            fill(context, Shapes.cartridge([(bottom, 1), (bottom + 3.2, 1)], turn: turn, lift: lift), look.body, camera)
        }
        context.drawLayer { layer in
            if !below { base(layer) }
            /// Drawn whole, then made see-through, so that no edge inside it shows.
            func seeThrough(_ opacity: Double, _ solid: Solid, _ tone: Tone) {
                var whole = layer
                whole.opacity = opacity
                whole.drawLayer { fill($0, solid, tone, camera) }
            }
            /// Within the clear part's walls, the whole way across.
            func inside(_ from: Double, _ to: Double, _ tone: Tone, _ opacity: Double) {
                seeThrough(
                    opacity, Shapes.cartridge([(from, 0.9), (to - 1, 0.9), (to, 0.84)], turn: turn, lift: lift), tone)
            }
            seeThrough(
                0.42,
                Shapes.cartridge(
                    [(bottom + 3.2, 1), (top - 2, 1), (top - 0.6, 0.95), (top, 0.87)], turn: turn, lift: lift),
                look.clear)
            inside(plunger - 2, plunger, look.body, 0.85)
            inside(plunger, top - 1.4, look.insulin, 0.75)
            // The barrel's own shine.
            let shine = [bottom + 4.5, top - 3].map {
                camera.see(Point3(x: Shapes.barrel.x - 2.6, y: $0 + lift, z: 6)).at
            }
            layer.stroke(
                Path { $0.addLines(shine) }, with: .color(.white.opacity(0.45)),
                style: StrokeStyle(lineWidth: 1.6 * camera.scale / 3, lineCap: .round))
            if below { base(layer) }
            fill(
                layer, Shapes.rod(1.9, [(top - 0.5, 1.2), (top + 3, 0.8), (top + 6.5, 0.55)], lift: lift), look.clear,
                camera)
            plug(layer, camera, from: top + 6, height: 6.5, turn: 0, lift: lift)
        }
    }

    /// A connector, with ridges so that a turn shows.
    private func plug(
        _ context: GraphicsContext, _ camera: Camera, from y: Double, height: Double, turn: Double, lift: Double,
        radius: Double = 3.6, tone: Tone? = nil
    ) {
        let tone = tone ?? look.plug
        fill(
            context, Shapes.rod(radius, [(y, 0.8), (y + 0.8, 1), (y + height - 0.8, 1), (y + height, 0.8)], lift: lift),
            tone, camera)
        for i in 0..<10 {
            let a = Double(i) / 10 * 2 * .pi + turn
            let x = sin(a), z = cos(a)
            guard camera.see(Point3(x: x, y: 0, z: z)).near > 0.12 else { continue }
            let line = [y + 1.4, y + height - 1.4].map {
                camera.see(
                    Point3(x: Shapes.barrel.x + x * radius, y: $0 + lift, z: Shapes.barrel.y + z * radius)
                ).at
            }
            context.stroke(
                Path { $0.addLines(line) }, with: .color(tone.lit(0.68)),
                style: StrokeStyle(lineWidth: 0.5 * camera.scale, lineCap: .round))
        }
    }

    private func pump(_ context: GraphicsContext, _ camera: Camera, middle: (GraphicsContext) -> Void) {
        if camera.pitch > 0 {
            fill(context, Shapes.lower, look.body, camera)
            fill(context, Shapes.upper, look.body, camera)
            middle(context)
        } else {
            fill(context, Shapes.upper, look.body, camera)
            middle(context)
            fill(context, Shapes.lower, look.body, camera)
        }
    }

    // MARK: Lines and arrows

    /// Lets the picture end softly at these edges, where what it shows goes on.
    private func fading(_ context: GraphicsContext, _ edges: Edge.Set, _ draw: (GraphicsContext) -> Void) {
        var context = context
        let all = CGRect(origin: .zero, size: StepCanvas.size), clear = Color.black.opacity(0)
        if edges.contains(.bottom) {
            context.clipToLayer {
                $0.fill(
                    Path(all),
                    with: .linearGradient(
                        Gradient(colors: [.black, clear]), startPoint: CGPoint(x: 0, y: all.maxY - 46),
                        endPoint: CGPoint(x: 0, y: all.maxY)))
            }
        }
        if !edges.isDisjoint(with: .horizontal) {
            let left = edges.contains(.leading) ? clear : .black, right = edges.contains(.trailing) ? clear : .black
            context.clipToLayer {
                $0.fill(
                    Path(all),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: left, location: 0), .init(color: .black, location: 0.16),
                            .init(color: .black, location: 0.84), .init(color: right, location: 1)
                        ]), startPoint: .zero, endPoint: CGPoint(x: all.maxX, y: 0)))
            }
        }
        context.drawLayer { draw($0) }
    }

    private func arrow(_ context: GraphicsContext, _ points: [CGPoint], opacity: Double = 1) {
        guard let end = points.last, points.count > 3 else { return }
        let before = points[points.count - 4]
        let a = atan2(end.y - before.y, end.x - before.x)
        var context = context
        context.opacity = opacity
        let style = StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)
        context.stroke(Path { $0.addLines(points) }, with: .color(look.arrow), style: style)
        let head = [2.45, -2.45].map { CGPoint(x: end.x + 11 * cos(a + $0), y: end.y + 11 * sin(a + $0)) }
        context.stroke(Path { $0.addLines([head[0], end, head[1]]) }, with: .color(look.arrow), style: style)
    }

    /// Around the barrel, at a height; from and to in degrees, 0 being the pump's right and 90 out of the curved side.
    private func ring(_ camera: Camera, y: Double, radius: Double, from: Double, to: Double) -> [CGPoint] {
        (0...24).map { i in
            let a = (from + (to - from) * Double(i) / 24) * .pi / 180
            return camera.see(
                Point3(x: Shapes.barrel.x + radius * cos(a), y: y, z: Shapes.barrel.y + radius * sin(a))
            ).at
        }
    }

    /// `flow` moves the light marks along it, away from its start; `nil` is still.
    private func tubing(_ context: GraphicsContext, _ path: Path, flow: Double?, isFull: Bool = true) {
        context.stroke(path, with: .color(look.tube), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        guard isFull else { return }
        context.stroke(path, with: .color(look.insulin.color), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        guard let flow else { return }
        context.stroke(
            path, with: .color(.white.opacity(0.75)),
            style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 17], dashPhase: -flow * 22))
    }

    private func drop(_ context: GraphicsContext, _ at: CGPoint, height h: Double, opacity: Double = 1) {
        guard h > 0.5 else { return }
        let r = h * 0.36, cy = at.y + h - r
        var path = Path()
        path.move(to: at)
        path.addCurve(
            to: CGPoint(x: at.x + r, y: cy), control1: CGPoint(x: at.x + r * 0.2, y: at.y + h * 0.28),
            control2: CGPoint(x: at.x + r, y: cy - r * 0.8))
        path.addArc(
            center: CGPoint(x: at.x, y: cy), radius: r, startAngle: .zero, endAngle: .degrees(180), clockwise: false)
        path.addCurve(
            to: at, control1: CGPoint(x: at.x - r, y: cy - r * 0.8),
            control2: CGPoint(x: at.x - r * 0.2, y: at.y + h * 0.28))
        var context = context
        context.opacity = opacity
        context.fill(path, with: .color(look.insulin.color))
        context.fill(
            Path(ellipseIn: CGRect(x: at.x - r * 0.55, y: cy - r * 0.15, width: r * 0.38, height: r * 0.6)),
            with: .color(.white.opacity(0.6)))
    }

    /// A drop that swells at `at` and falls, once a loop.
    private func drip(_ context: GraphicsContext, at: CGPoint, height: Double, fall: Double) {
        let grown = part(0.05, 0.62), falling = max(0, (time - 0.62) / 0.33)
        guard falling < 1 else { return }
        let y = at.y - 1 + fall * falling * falling
        drop(
            context, CGPoint(x: at.x, y: y), height: height * (0.12 + 0.88 * grown),
            opacity: 1 - max(0, falling - 0.6) / 0.4)
    }

    /// The tubing's far end, a connector with its needle pointing down, `at` being the needle's tip.
    private func tip(_ context: GraphicsContext, _ at: CGPoint, scale s: Double) {
        needle(context, from: CGPoint(x: at.x, y: at.y - 10 * s), to: at, scale: s)
        let body = CGRect(x: at.x - 7 * s, y: at.y - 21 * s, width: 14 * s, height: 13 * s)
        context.fill(Path(roundedRect: body, cornerRadius: 3.5 * s), with: .color(look.plug.color))
        for x in [-3.6, 0, 3.6] {
            context.stroke(
                Path {
                    $0.move(to: CGPoint(x: at.x + x * s, y: at.y - 18 * s))
                    $0.addLine(to: CGPoint(x: at.x + x * s, y: at.y - 11 * s))
                }, with: .color(look.plug.lit(0.72)), style: StrokeStyle(lineWidth: 1.2 * s, lineCap: .round))
        }
    }

    private func needle(_ context: GraphicsContext, from: CGPoint, to: CGPoint, scale s: Double) {
        context.stroke(
            Path { $0.addLines([from, to]) }, with: .color(look.plug.lit(0.58)),
            style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round))
    }

    // MARK: 1 and 2, the cartridge

    private func swap(_ context: GraphicsContext, isNew: Bool) {
        let camera = Camera(yaw: -0.42, pitch: 0.62, scale: 2.7, middle: CGPoint(x: 180, y: 153))
        shadow(context, CGRect(x: 116, y: 199, width: 128, height: 18))
        let open = 48 * Double.pi / 180
        let turned: Double, lift: Double, shown: Double
        if isNew {
            shown = part(0, 0.1) * (1 - part(0.94, 1))
            lift = 15 * (1 - part(0.08, 0.38))
            turned = open * (1 - part(0.44, 0.72))
        } else {
            shown = part(0, 0.08) * (1 - part(0.74, 0.86))
            turned = open * part(0.14, 0.42)
            lift = 15 * part(0.48, 0.8)
        }
        pump(context, camera) { cartridge($0, camera, turn: turned, lift: lift, isFull: isNew, opacity: shown) }
        // Up at the wide side's edge, where there's something to push. Seen from the tubing's end, counterclockwise is off.
        let points = ring(camera, y: Shapes.length + 3, radius: 21, from: isNew ? 108 : 186, to: isNew ? 186 : 108)
        let when = isNew ? part(0.34, 0.44) * (1 - part(0.74, 0.84)) : part(0.06, 0.14) * (1 - part(0.46, 0.54))
        arrow(context, points, opacity: when)
    }

    private func shadow(_ context: GraphicsContext, _ rect: CGRect) {
        var context = context
        context.addFilter(.blur(radius: 6))
        context.fill(Path(ellipseIn: rect), with: .color(look.shadow))
    }

    // MARK: 3, the tubing

    private func connect(_ context: GraphicsContext) {
        fading(context, [.bottom, .trailing]) { context in
            let camera = Camera(yaw: -0.35, pitch: 0.32, scale: 3.3, middle: CGPoint(x: 128, y: 190))
            pump(context, camera) { cartridge($0, camera, turn: 0, lift: 0, isFull: true) }
            let y = Shapes.length + 11
            let shown = part(0, 0.1) * (1 - part(0.93, 1))
            let gap = 9 * (1 - part(0.12, 0.34)) + 2.2 * (1 - part(0.4, 0.74))
            var layer = context
            layer.opacity = shown
            // Clockwise as it goes on, seen from the tubing it's on.
            let spin = -4.2 * part(0.4, 0.74)
            let from = camera.see(Point3(x: Shapes.barrel.x, y: y + 7 + gap, z: 0)).at
            let path = Path {
                $0.move(to: from)
                $0.addCurve(
                    to: CGPoint(x: 372, y: 104), control1: CGPoint(x: from.x, y: from.y - 58),
                    control2: CGPoint(x: 312, y: 0))
            }
            tubing(layer, path, flow: nil, isFull: false)
            plug(layer, camera, from: y, height: 7, turn: spin, lift: gap, radius: 4.3)
            let turn = ring(camera, y: y + 3.5 + gap, radius: 12.5, from: 28, to: 148)
            arrow(layer, turn, opacity: part(0.3, 0.4) * (1 - part(0.76, 0.86)))
        }
    }

    // MARK: 4 and 5, filling it

    private func hold(_ context: GraphicsContext) {
        // From below, where the button is: at the end away from the tubing, on the side away from the cartridge.
        let camera = Camera(yaw: -0.30, pitch: -0.72, scale: 2.6, middle: CGPoint(x: 152, y: 112))
        let from = camera.see(Point3(x: Shapes.barrel.x, y: Shapes.length + 12, z: 0)).at
        // Where it ends is the next step's.
        fading(context, [.trailing]) {
            let path = Path {
                $0.move(to: from)
                $0.addCurve(
                    to: CGPoint(x: 372, y: 96), control1: CGPoint(x: from.x, y: -6), control2: CGPoint(x: 300, y: -4))
            }
            tubing($0, path, flow: time * 3)
        }
        pump(context, camera) { cartridge($0, camera, turn: 0, lift: 0, isFull: true) }
        button(context, camera)
        finger(context, camera)
    }

    private func button(_ context: GraphicsContext, _ camera: Camera) {
        let x0 = -13.0, x1 = -4.2, z0 = -4.0, z1 = 2.6
        func outline(_ inset: Double) -> Path {
            let c = [
                (x0 - inset, z0 - inset), (x1 + inset, z0 - inset), (x1 + inset, z1 + inset), (x0 - inset, z1 + inset)
            ]
            return Path {
                $0.addLines(c.map { camera.see(Point3(x: $0.0, y: -Shapes.length, z: $0.1)).at })
                $0.closeSubpath()
            }
        }
        context.stroke(
            outline(0.8), with: .color(look.body.lit(0.5)), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        context.fill(outline(0), with: .color(look.button.color))
        context.stroke(outline(0), with: .color(look.button.color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
    }

    private func finger(_ context: GraphicsContext, _ camera: Camera) {
        let spot = camera.see(Point3(x: -8.6, y: -Shapes.length, z: -0.7)).at
        // It stays down. The rings say it's a hold, not a press.
        for i in 0..<2 {
            let t = (time * 1 + Double(i) / 2).truncatingRemainder(dividingBy: 1)
            let r = 13 + 17 * t
            context.stroke(
                Path(ellipseIn: CGRect(x: spot.x - r, y: spot.y - r * 0.62, width: 2 * r, height: 1.24 * r)),
                with: .color(look.arrow.opacity(0.75 * (1 - t))), lineWidth: 2.6)
        }
        // From beside it, so that the button still shows.
        var context = context
        context.translateBy(x: spot.x - 1, y: spot.y + 1)
        context.rotate(by: .degrees(33))
        var shape = Path()
        shape.move(to: CGPoint(x: -17, y: 150))
        shape.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: -15, y: 26), control2: CGPoint(x: -13, y: 0))
        shape.addCurve(to: CGPoint(x: 17, y: 150), control1: CGPoint(x: 13, y: 0), control2: CGPoint(x: 15, y: 26))
        shape.closeSubpath()
        context.fill(shape, with: .color(look.finger))
        context.stroke(shape, with: .color(look.skinEdge), lineWidth: 1.5)
        let nail = Path(roundedRect: CGRect(x: -6.5, y: 5, width: 13, height: 15), cornerRadius: 6)
        context.fill(nail, with: .color(look.pad.opacity(0.55)))
        context.stroke(nail, with: .color(look.skinEdge), lineWidth: 1)
    }

    private func drops(_ context: GraphicsContext) {
        let set = CGPoint(x: 92, y: 118), end = CGPoint(x: 268, y: 118)
        fading(context, .horizontal) { context in
            let toEnd = Path {
                $0.move(to: CGPoint(x: 370, y: 62))
                $0.addCurve(
                    to: CGPoint(x: end.x, y: 78), control1: CGPoint(x: 336, y: 2), control2: CGPoint(x: end.x, y: 2))
            }
            context.stroke(toEnd, with: .color(look.tube), style: StrokeStyle(lineWidth: 9, lineCap: .round))
            context.stroke(
                toEnd, with: .color(look.insulin.color), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            newSet(context, set)
        }
        tip(context, end, scale: 1.9)
        for at in [set, end] { drip(context, at: at, height: 30, fall: 44) }
    }

    /// The next steps' set, not on the body yet, held needle down, `at` being the needle's tip. It has no inserter, as
    /// some sets go in by hand.
    private func newSet(_ context: GraphicsContext, _ at: CGPoint) {
        let size = 1.15
        needle(context, from: CGPoint(x: at.x, y: at.y - 26), to: at, scale: 1.9)
        // Turned around, so that its tubing leaves to the left.
        var turned = context
        turned.translateBy(x: at.x, y: at.y - 26)
        turned.scaleBy(x: -size, y: size)
        let path = Path {
            $0.move(to: CGPoint(x: 38, y: -12))
            $0.addCurve(to: CGPoint(x: 92, y: -62), control1: CGPoint(x: 70, y: -12), control2: CGPoint(x: 62, y: -58))
        }
        tubing(turned, path, flow: nil)
        grip(turned, CGPoint(x: 15, y: -12), scale: 1)
        set(turned, .zero, scale: 1)
    }

    // MARK: 6 and 7, the infusion set

    /// Skin from its side, seen as a gentle hill.
    private func skin(_ context: GraphicsContext, top: Double, bulge: Double) {
        let line = Path {
            $0.move(to: CGPoint(x: 0, y: top + bulge))
            $0.addQuadCurve(to: CGPoint(x: 360, y: top + bulge), control: CGPoint(x: 180, y: top - bulge))
        }
        var area = line
        area.addLine(to: CGPoint(x: 360, y: 230))
        area.addLine(to: CGPoint(x: 0, y: 230))
        area.closeSubpath()
        context.fill(
            area,
            with: .linearGradient(
                Gradient(colors: [look.skin, look.skin.opacity(0)]), startPoint: CGPoint(x: 0, y: top),
                endPoint: CGPoint(x: 0, y: 230)))
        context.stroke(line, with: .color(look.skinEdge), lineWidth: 2.5)
    }

    /// The set from its side, `at` being the middle of its underside: a pad with a low clear housing on it.
    private func set(_ context: GraphicsContext, _ at: CGPoint, scale s: Double) {
        let pad = Path(
            roundedRect: CGRect(x: at.x - 46 * s, y: at.y - 4 * s, width: 92 * s, height: 5 * s), cornerRadius: 2.5 * s)
        context.fill(pad, with: .color(look.pad))
        context.stroke(pad, with: .color(look.skinEdge), lineWidth: 1.2)
        var housing = Path()
        housing.move(to: CGPoint(x: at.x - 22 * s, y: at.y - 4 * s))
        housing.addCurve(
            to: CGPoint(x: at.x + 2 * s, y: at.y - 19 * s), control1: CGPoint(x: at.x - 18 * s, y: at.y - 14 * s),
            control2: CGPoint(x: at.x - 12 * s, y: at.y - 19 * s))
        housing.addLine(to: CGPoint(x: at.x + 12 * s, y: at.y - 19 * s))
        housing.addQuadCurve(
            to: CGPoint(x: at.x + 15 * s, y: at.y - 16 * s), control: CGPoint(x: at.x + 15 * s, y: at.y - 19 * s))
        housing.addLine(to: CGPoint(x: at.x + 15 * s, y: at.y - 4 * s))
        housing.closeSubpath()
        context.fill(housing, with: .color(look.plug.color))
        context.stroke(housing, with: .color(look.plug.lit(0.75)), lineWidth: 1.2)
    }

    /// The tubing coming in from the right to its connector, whose needle points at the set.
    private func line(
        _ context: GraphicsContext, to end: CGPoint, scale s: Double, flow: Double?, showsNeedle: Bool = true
    ) {
        let path = Path {
            $0.move(to: CGPoint(x: 372, y: end.y - 46 * s))
            $0.addCurve(
                to: CGPoint(x: end.x + 24 * s, y: end.y), control1: CGPoint(x: 330, y: end.y - 58 * s),
                control2: CGPoint(x: end.x + 62 * s, y: end.y))
        }
        tubing(context, path, flow: flow)
        if showsNeedle { needle(context, from: end, to: CGPoint(x: end.x - 13 * s, y: end.y), scale: s) }
        grip(context, end, scale: s)
    }

    private func grip(_ context: GraphicsContext, _ end: CGPoint, scale s: Double) {
        let shape = Path(
            roundedRect: CGRect(x: end.x, y: end.y - 7 * s, width: 24 * s, height: 14 * s), cornerRadius: 4 * s)
        context.fill(shape, with: .color(look.plug.lit(0.9)))
        context.stroke(shape, with: .color(look.plug.lit(0.7)), lineWidth: 1.2)
    }

    private func place(_ context: GraphicsContext, isJoined: Bool) {
        fading(context, .horizontal) { context in
            skin(context, top: 158, bulge: 18)
            var layer = context
            layer.opacity = part(0, 0.1) * (1 - part(0.93, 1))
            let down = isJoined ? part(0.16, 0.56) : part(0.12, 0.4)
            let at = CGPoint(x: 168, y: 160 - 62 * (1 - down))
            // The cannula, until it's under the skin.
            layer.stroke(
                Path {
                    $0.move(to: at)
                    $0.addLine(to: CGPoint(x: at.x, y: min(at.y + 18, 160)))
                }, with: .color(look.plug.lit(0.7)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            if isJoined {
                line(layer, to: CGPoint(x: 183, y: at.y - 12), scale: 1, flow: nil, showsNeedle: false)
                set(layer, at, scale: 1)
            } else {
                line(layer, to: CGPoint(x: 183 + 58 * (1 - part(0.54, 0.78)), y: 148), scale: 1, flow: nil)
                set(layer, at, scale: 1)
                let across = part(0.46, 0.54) * (1 - part(0.78, 0.86))
                arrow(layer, (0...6).map { CGPoint(x: 262 - Double($0) * 7.5, y: 112) }, opacity: across)
            }
            let first = part(0.05, 0.12) * (1 - (isJoined ? part(0.58, 0.68) : part(0.4, 0.5)))
            arrow(layer, (0...6).map { CGPoint(x: 100, y: 84 + Double($0) * 7.5) }, opacity: first)
        }
    }

    private func cannula(_ context: GraphicsContext) {
        fading(context, .horizontal) { context in
            skin(context, top: 104, bulge: 8)
            let at = CGPoint(x: 160, y: 104), foot = CGPoint(x: 160, y: 158)
            // A little that spreads out and is gone, once.
            let spread = part(0.3, 0.85)
            for (i, side) in [-1.0, 0, 1].enumerated() {
                let size = 7 + (i == 1 ? 2.0 : 0)
                let p = CGPoint(x: foot.x + side * 17 * spread, y: foot.y + 4 + (i == 1 ? 20 : 11) * spread)
                context.fill(
                    Path(ellipseIn: CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)),
                    with: .color(look.insulin.color.opacity(part(0.25, 0.4) * (1 - part(0.7, 0.95)))))
            }
            let path = Path {
                $0.move(to: at)
                $0.addLine(to: foot)
            }
            context.stroke(path, with: .color(look.tube), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            context.stroke(path, with: .color(look.insulin.color), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            line(context, to: CGPoint(x: 181, y: 87), scale: 1.45, flow: time * 2, showsNeedle: false)
            set(context, at, scale: 1.45)
        }
    }
}


#Preview {
    ScrollView {
        ForEach(CartridgeStepFigure.allCases, id: \.self) { CartridgeStepPicture($0).padding() }
    }
}
