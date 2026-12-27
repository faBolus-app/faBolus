import PhoneApp
import RemoteHost
import RemoteProtocol
import SwiftUI
import faBolusDesign

/// What the faBolus clock on the watch shows around the time and glucose. Not the values other watch faces show, which are
/// `WatchFaceValuesView`'s.
struct WatchClockSettingsView: View {
    @Bindable var settings: AppSettings
    /// A `ClockPlaceToken`'s raw value. From Xcode 27 the app's tests refer to the type of a view's state, and they
    /// don't link RemoteProtocol.
    @State private var editing: String?
    /// A ready-made layout replaces every place, so it asks first.
    @State private var replacing: Replacement?

    private enum Replacement: String {
        case suggested, dateOnly
    }

    var body: some View {
        Form {
            Section {
                WatchClockPreview(clock: settings.watchClock) { editing = $0.rawValue }
                    .frame(maxWidth: 280).frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("Example values. Tap a place to change it.").frame(maxWidth: .infinity)
            }
            Section {
                Toggle("Show it on the watch", isOn: shown)
                Toggle(isOn: afterBolus) {
                    Text("Go to it after sending a bolus")
                    Text("The bolus shows there. Tap it for Cancel.")
                }
            }
            Section {
                Picker("Time", selection: $settings.watchClock.analog) {
                    Text("Digital").tag(false)
                    Text("Analog").tag(true)
                }
                if settings.watchClock.analog {
                    Picker("Hands", selection: $settings.watchClock.hands) {
                        ForEach(ClockHandsToken.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Dial", selection: $settings.watchClock.dial) {
                        ForEach(ClockDialToken.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                    }
                    Toggle("Second hand", isOn: $settings.watchClock.secondHand)
                    Toggle("Glucose as its own dial", isOn: $settings.watchClock.glucoseDial)
                }
            } header: {
                Text("Face")
            } footer: {
                if settings.watchClock.analog {
                    Text("A hand can hide a value for a while. The watch’s other screens always show it.")
                }
            }
            Section("Places") {
                ForEach(ClockPlaceToken.allCases, id: \.self) { place in
                    NavigationLink {
                        WatchClockPlaceView(settings: settings, place: place)
                    } label: {
                        LabeledContent(
                            place.label(analog: settings.watchClock.analog),
                            value: settings.watchClock.shownLabel(at: place))
                    }
                }
            }
            Section {
                Toggle("One color for icons and circles", isOn: $settings.watchClock.plainColors)
                if ClockPlaceToken.allCases.contains(where: { settings.watchClock.item(at: $0) == .reservoir }) {
                    Picker("Reservoir circle is full at", selection: $settings.watchClock.reservoirFullUnits) {
                        Text("Cartridge size").tag(Int?.none)
                        ForEach(WatchClockChoices.reservoirFullOptions, id: \.self) { units in
                            Text("\(units) U").tag(Int?.some(units))
                        }
                    }
                }
            } footer: {
                Text("Low and empty keep their warning colors. On a t:slim, choose the amount you usually fill.")
            }
            Section {
                Button("Use the suggested layout") { replacing = .suggested }
                Button("Show only the date") { replacing = .dateOnly }
            }
        }
        .navigationTitle("faBolus clock")
        .alert(
            replacing == .dateOnly ? "Show only the date?" : "Use the suggested layout?",
            isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }), presenting: replacing
        ) { layout in
            Button("Replace my places", role: .destructive) {
                settings.watchClock.places =
                    layout == .dateOnly ? WatchClockPreferences().places : WatchClockChoices.suggested
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It replaces what every place shows now.")
        }
        .navigationDestination(item: $editing) { editing in
            if let place = ClockPlaceToken(rawValue: editing) {
                WatchClockPlaceView(settings: settings, place: place)
            }
        }
    }
}

extension WatchClockSettingsView {
    private var shown: Binding<Bool> {
        Binding(
            get: { settings.watchScreenOrder.contains(WatchScreen.clock.rawValue) },
            set: { on in
                if on {
                    showClock()
                } else if settings.watchScreenOrder.count > 1 {
                    settings.watchScreenOrder.removeAll { $0 == WatchScreen.clock.rawValue }
                }
            })
    }

    /// One switch for the three settings it takes: the watch goes to the clock, has it among its screens, and shows the
    /// bolus somewhere on it. It reads as on only when all three are.
    private var afterBolus: Binding<Bool> {
        Binding(
            get: {
                settings.watchClockAfterBolus && settings.watchClock.bolusPlace != nil
                    && settings.watchScreenOrder.contains(WatchScreen.clock.rawValue)
            },
            set: { on in
                settings.watchClockAfterBolus = on
                guard on else { return }
                showClock()
                if settings.watchClock.bolusPlace == nil {
                    settings.watchClock.bolusPlace = ClockPlaceToken.bottom.rawValue
                }
            })
    }

    private func showClock() {
        guard !settings.watchScreenOrder.contains(WatchScreen.clock.rawValue) else { return }
        settings.watchScreenOrder.append(WatchScreen.clock.rawValue)
    }
}

/// One place of the faBolus clock: nothing, or a value and how it is drawn, and whether a running bolus takes it.
struct WatchClockPlaceView: View {
    @Bindable var settings: AppSettings
    let place: ClockPlaceToken

    private var item: ClockItemToken? { settings.watchClock.item(at: place) }
    private var analog: Bool { settings.watchClock.analog }
    private var isLine: Bool { place.isLine(analog: analog) }

    private var takesBolus: Bool { settings.watchClock.bolusPlace == place.rawValue }

    var body: some View {
        Form {
            Section {
                WatchClockPreview(clock: settings.watchClock, picked: place)
                    .frame(maxWidth: 240).frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear).allowsHitTesting(false).accessibilityHidden(true)
            }
            if let item {
                Section {
                    Picker("Style", selection: style) {
                        ForEach(place.styles(for: item, analog: analog), id: \.self) {
                            Text($0.label(line: isLine)).tag($0)
                        }
                    }
                } footer: {
                    if let level = item.level, !isLine {
                        switch settings.watchClock.style(at: place) {
                        case .plain, .bareIcon:
                            if item.pictureSaysIt { Text("The picture fills with \(level).") }
                        default: Text("The circle fills with \(level).")
                        }
                    }
                }
            }
            Section { choice(nil) }
            ForEach(WatchClockChoices.groups) { group in
                Section(group.title) {
                    // Beside the values, as it is one more thing the place can show, on top of the one chosen.
                    if group.items.contains(.lastBolus) { bolusChoice }
                    ForEach(group.items, id: \.self) { choice($0) }
                }
            }
        }
        .navigationTitle(place.label(analog: analog))
    }

    private var style: Binding<ClockStyleToken> {
        Binding(
            get: { settings.watchClock.style(at: place) }, set: { settings.watchClock.setStyle($0, at: place) })
    }

    /// A running bolus shows in one place only: choosing it here moves it from any other.
    private var bolusChoice: some View {
        Button {
            settings.watchClock.bolusPlace = takesBolus ? nil : place.rawValue
        } label: {
            HStack {
                Label {
                    Text("Running bolus")
                    Text("Takes this place while one runs").font(.caption).foregroundStyle(.secondary)
                } icon: {
                    StatusFigure.bolus.symbol
                }
                .foregroundStyle(Color.primary)
                Spacer()
                if takesBolus { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
        .accessibilityAddTraits(takesBolus ? .isSelected : [])
    }

    private func choice(_ option: ClockItemToken?) -> some View {
        Button {
            settings.watchClock.show(option, at: place)
        } label: {
            HStack {
                Label {
                    Text(option?.label ?? "Nothing")
                } icon: {
                    option?.image ?? Image(systemName: "circle.dashed")
                }
                .foregroundStyle(Color.primary)
                Spacer()
                if option == item { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
        .accessibilityAddTraits(option == item ? .isSelected : [])
    }
}

/// The clock screen with example values, laid out as the watch lays it out (faBolusGarmin's `ClockPlaces`).
struct WatchClockPreview: View {
    let clock: WatchClockPreferences
    /// The place being changed, ringed. It shows its value rather than the bolus, so the choice is seen as it changes.
    var picked: ClockPlaceToken?
    var select: ((ClockPlaceToken) -> Void)?

    private struct Spot {
        var x: CGFloat
        var y: CGFloat
        var radius: CGFloat
    }

    private var bolusPlace: ClockPlaceToken? { clock.bolusPlace.flatMap(ClockPlaceToken.init(rawValue:)) }

    private var corners: Bool {
        [ClockPlaceToken.topLeft, .topRight, .bottomLeft, .bottomRight].contains {
            clock.item(at: $0) != nil || $0 == bolusPlace
        }
    }

    /// The analog face with nothing around the edge: the places take the room the marks would.
    private var open: Bool { clock.analog && ClockDialToken(rawValue: clock.dial) == .blank }
    /// And with nothing at the bottom, not even a bolus to come: the glucose takes that room.
    private var low: Bool { open && clock.item(at: .bottom) == nil && bolusPlace != .bottom }

    private var glucoseY: CGFloat { low ? 0.73 : open ? 0.685 : clock.analog ? 0.655 : corners ? 0.625 : 0.62 }
    private var ageY: CGFloat { low ? 0.862 : open ? 0.813 : clock.analog ? 0.783 : corners ? 0.77 : 0.79 }
    private var dialY: CGFloat { low ? 0.80 : open ? 0.75 : 0.712 }

    /// As fractions of the screen. With every corner empty, their outlines keep clear of the time.
    private func spot(_ place: ClockPlaceToken) -> Spot {
        if open {
            switch place {
            case .top: return Spot(x: 0.5, y: 0.115, radius: 0.080)
            case .topLeft: return Spot(x: 0.21, y: 0.21, radius: 0.064)
            case .topRight: return Spot(x: 0.79, y: 0.21, radius: 0.064)
            case .left: return Spot(x: 0.125, y: 0.5, radius: 0.090)
            case .right: return Spot(x: 0.875, y: 0.5, radius: 0.090)
            case .bottomLeft: return Spot(x: 0.185, y: 0.76, radius: 0.06)
            case .bottomRight: return Spot(x: 0.815, y: 0.76, radius: 0.06)
            // Small under the lower glucose while it is empty, only to be tapped: the watch draws nothing there.
            case .bottom: return low ? Spot(x: 0.5, y: 0.96, radius: 0.03) : Spot(x: 0.5, y: 0.924, radius: 0.046)
            }
        }
        if clock.analog {
            switch place {
            case .top: return Spot(x: 0.5, y: 0.155, radius: 0.080)
            case .topLeft: return Spot(x: 0.25, y: 0.25, radius: 0.064)
            case .topRight: return Spot(x: 0.75, y: 0.25, radius: 0.064)
            case .left: return Spot(x: 0.167, y: 0.5, radius: 0.090)
            case .right: return Spot(x: 0.833, y: 0.5, radius: 0.090)
            case .bottomLeft: return Spot(x: 0.21, y: 0.74, radius: 0.06)
            case .bottomRight: return Spot(x: 0.79, y: 0.74, radius: 0.06)
            case .bottom: return Spot(x: 0.5, y: 0.887, radius: 0.046)
            }
        }
        switch place {
        case .top: return Spot(x: 0.5, y: corners ? 0.11 : 0.18, radius: 0)
        case .topLeft: return Spot(x: corners ? 0.21 : 0.25, y: corners ? 0.213 : 0.16, radius: 0.066)
        case .topRight: return Spot(x: corners ? 0.79 : 0.75, y: corners ? 0.213 : 0.16, radius: 0.066)
        case .left: return corners ? Spot(x: 0.128, y: 0.625, radius: 0.09) : Spot(x: 0.145, y: 0.62, radius: 0.098)
        case .right: return corners ? Spot(x: 0.872, y: 0.625, radius: 0.09) : Spot(x: 0.855, y: 0.62, radius: 0.098)
        case .bottomLeft: return Spot(x: 0.213, y: 0.815, radius: 0.064)
        case .bottomRight: return Spot(x: 0.787, y: 0.815, radius: 0.064)
        case .bottom: return Spot(x: 0.5, y: corners ? 0.897 : 0.905, radius: 0)
        }
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack {
                Circle().fill(.black)
                if clock.analog {
                    WatchDialPreview(style: ClockDialToken(rawValue: clock.dial) ?? .marks)
                } else {
                    Text(verbatim: "10:08").font(.system(size: w * 0.235)).foregroundStyle(.white)
                        .position(x: w / 2, y: w * (corners ? 0.405 : 0.35))
                }
                if clock.analog, clock.glucoseDial {
                    glucoseDial(w).position(x: w / 2, y: w * dialY)
                } else {
                    Text(verbatim: "124").font(.system(size: w * 0.13)).foregroundStyle(.green)
                        .position(x: w / 2, y: w * glucoseY)
                    Text(verbatim: "2 min ago").font(.system(size: w * 0.062)).foregroundStyle(.white.opacity(0.7))
                        .padding(.horizontal, w * 0.04).padding(.vertical, w * 0.008)
                        .background(Capsule().fill(.white.opacity(0.15)))
                        .position(x: w / 2, y: w * ageY)
                }
                ForEach(ClockPlaceToken.allCases, id: \.self) { place in
                    let s = spot(place)
                    Button {
                        select?(place)
                    } label: {
                        content(place, radius: s.radius * w, width: w)
                            .overlay {
                                if place == picked {
                                    RoundedRectangle(cornerRadius: w * 0.1).strokeBorder(Color.blue, lineWidth: 3)
                                        .padding(-w * 0.025)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(place.label(analog: clock.analog))
                    .accessibilityValue(
                        (clock.item(at: place)?.label ?? "Nothing") + (place == bolusPlace ? ", or a bolus" : "")
                    )
                    .position(x: s.x * w, y: s.y * w)
                }
                if clock.analog {
                    WatchHandsPreview(
                        style: ClockHandsToken(rawValue: clock.hands) ?? .sword, second: clock.secondHand)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .dynamicTypeSize(.medium)
    }

    @ViewBuilder private func content(_ place: ClockPlaceToken, radius: CGFloat, width w: CGFloat) -> some View {
        if place == bolusPlace, place != picked {
            if place.isLine(analog: clock.analog) {
                HStack(spacing: w * 0.015) {
                    WatchBolusDrop(filled: 0.6, plain: clock.plainColors).frame(width: w * 0.058, height: w * 0.075)
                    Text(verbatim: "Delivering 3.20 U").foregroundStyle(.white.opacity(0.7))
                }
                .font(.system(size: w * 0.062))
            } else {
                WatchBolusDrop(filled: 0.6, plain: clock.plainColors, text: "3.20")
                    .frame(width: radius * 2, height: radius * 2.3).contentShape(Rectangle())
            }
        } else if let item = clock.item(at: place) {
            if place.isLine(analog: clock.analog) {
                line(item, place, w)
            } else if clock.style(at: place) == .line {
                Text(verbatim: item.example.line).font(.system(size: w * 0.095, weight: .semibold))
                    .foregroundStyle(.white).fixedSize().contentShape(Rectangle())
            } else {
                circle(item, clock.style(at: place), radius)
            }
        } else if place.isLine(analog: clock.analog) {
            RoundedRectangle(cornerRadius: w * 0.03).strokeBorder(Self.empty, style: Self.dashes)
                .frame(width: w * 0.3, height: w * 0.075).contentShape(Rectangle())
        } else {
            Circle().strokeBorder(Self.empty, style: Self.dashes).frame(width: radius * 2, height: radius * 2)
                .contentShape(Circle())
        }
    }

    /// The glucose's own dial: its scale in the ranges' colors, a marker at the reading, the number and its age.
    private func glucoseDial(_ w: CGFloat) -> some View {
        let r = w * 0.142
        let bands: [(Double, Double, Color)] = [
            (0, 0.115, .red), (0.115, 0.542, .green), (0.542, 0.808, .yellow), (0.808, 1, .orange)
        ]
        return ZStack {
            ForEach(bands.indices, id: \.self) { i in
                Circle().trim(from: bands[i].0 * 0.75, to: bands[i].1 * 0.75)
                    .stroke(bands[i].2.opacity(0.55), lineWidth: w * 0.011).rotationEffect(.degrees(135))
            }
            Circle().fill(.white).frame(width: w * 0.03, height: w * 0.03).offset(x: r)
                .rotationEffect(.degrees(135 + 270 * 84 / 260))
            VStack(spacing: 0) {
                Text(verbatim: "2m").font(.system(size: r * 0.34)).foregroundStyle(.white.opacity(0.7))
                Text(verbatim: "124").font(.system(size: r * 0.72)).foregroundStyle(.green)
                Image(systemName: "arrow.right").font(.system(size: r * 0.32, weight: .semibold)).foregroundStyle(
                    .green)
            }
        }
        .frame(width: r * 2, height: r * 2)
    }

    private func line(_ item: ClockItemToken, _ place: ClockPlaceToken, _ w: CGFloat) -> some View {
        HStack(spacing: w * 0.015) {
            if clock.style(at: place) != .value, item.letters == nil {
                item.image.foregroundStyle(tint(item))
            }
            Text(verbatim: item.example.line).foregroundStyle(.white.opacity(0.7))
        }
        .font(.system(size: w * 0.062))
    }

    private func circle(_ item: ClockItemToken, _ style: ClockStyleToken, _ r: CGFloat) -> some View {
        ZStack {
            if style != .plain, style != .bareIcon {
                if let level = item.example.level {
                    Circle().stroke(.white.opacity(0.22), lineWidth: r * 0.13)
                    Circle().trim(from: 0, to: level).stroke(tint(item), lineWidth: r * 0.13)
                        .rotationEffect(.degrees(-90))
                } else {
                    Circle().fill(.white.opacity(0.13))
                }
            }
            VStack(spacing: 0) {
                if style != .value {
                    Group {
                        if let letters = item.letters {
                            Text(verbatim: letters).font(.system(size: r * 0.42))
                        } else {
                            item.image.font(.system(size: r * iconScale(style)))
                        }
                    }
                    .foregroundStyle(tint(item))
                }
                if style != .icon, style != .bareIcon {
                    Text(verbatim: item.example.short).font(.system(size: r * (style == .value ? 0.75 : 0.6)))
                        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
                }
            }
            .padding(r * 0.2)
        }
        .frame(width: r * 2, height: r * 2)
        .contentShape(Circle())
    }

    private func iconScale(_ style: ClockStyleToken) -> CGFloat {
        switch style {
        case .icon: return 0.85
        case .bareIcon: return 1.2
        case .value, .both, .plain, .line: return 0.5
        }
    }

    private func tint(_ item: ClockItemToken) -> Color {
        if clock.plainColors { return Color(white: 0.82) }
        switch item {
        case .reservoir, .iob, .basal, .controlIQ, .lastBolus, .lastBolusTime, .autoCorrection:
            return Color(red: 0.37, green: 0.70, blue: 1)
        case .battery, .watchBattery, .link: return Color(red: 0.36, green: 0.88, blue: 0.75)
        case .sensorStarted, .sensorLeft, .lastCalibration: return Color(red: 0.73, green: 0.64, blue: 1)
        case .heartRate, .steps, .floors, .activeMinutes, .distance, .calories, .stress, .respiration:
            return Color(red: 1, green: 0.62, blue: 0.77)
        case .carbRatio, .isf, .target, .alerts, .notifications, .weather, .date, .seconds: return Color(white: 0.82)
        }
    }

    private static let empty = Color.white.opacity(0.35)
    private static let dashes = StrokeStyle(lineWidth: 1, dash: [3, 3])
}

/// The analog dial's marks, drawn as the watch draws them (faBolusGarmin's `ClockFace`).
private struct WatchDialPreview: View {
    let style: ClockDialToken

    var body: some View {
        Canvas { context, size in
            let c = size.width / 2
            func point(_ angle: Double, _ out: Double) -> CGPoint {
                CGPoint(x: c + c * out * sin(angle), y: c - c * out * cos(angle))
            }
            func dot(_ angle: Double, _ out: Double, _ radius: Double, _ color: Color) {
                let p = point(angle, out)
                let r = c * radius
                context.fill(
                    Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(color))
            }
            func bar(_ angle: Double, _ from: Double, _ to: Double, _ half: Double, _ color: Color) {
                var path = Path()
                path.move(to: point(angle, from))
                path.addLine(to: point(angle, to))
                context.stroke(path, with: .color(color), lineWidth: c * half * 2)
            }
            let mark = Color(white: 0.9)
            let minor = Color(white: 0.4)
            if style == .track {
                for out in [0.925, 0.98] {
                    let r = c * out
                    context.stroke(
                        Path(ellipseIn: CGRect(x: c - r, y: c - r, width: r * 2, height: r * 2)),
                        with: .color(Color(white: 0.6)), lineWidth: 0.7)
                }
            }
            for i in 0..<60 {
                let angle = Double(i) * .pi / 30
                let hour = i % 5 == 0
                let quarter = i % 15 == 0
                switch style {
                case .blank: break
                case .track:
                    bar(angle, hour ? 0.90 : 0.925, 0.98, hour ? 0.013 : 0.004, hour ? mark : Color(white: 0.6))
                case .minimal:
                    if quarter { bar(angle, 0.93, 0.985, 0.012, mark) } else if hour { dot(angle, 0.965, 0.013, mark) }
                case .marks, .numbers, .diver:
                    guard hour else {
                        dot(angle, 0.965, 0.008, minor)
                        continue
                    }
                    if style == .numbers {
                        context.draw(
                            Text(verbatim: "\(i == 0 ? 12 : i / 5)").font(.system(size: c * 0.115))
                                .foregroundStyle(quarter ? .white : Color(white: 0.7)), at: point(angle, 0.93))
                    } else if style == .marks {
                        bar(angle, 0.94, 0.985, quarter ? 0.017 : 0.010, mark)
                    } else if i == 0 {
                        var path = Path()
                        path.addLines([
                            CGPoint(x: c * 0.95, y: c * 0.012), CGPoint(x: c * 1.05, y: c * 0.012),
                            CGPoint(x: c, y: c * 0.095)
                        ])
                        context.fill(path, with: .color(mark))
                    } else if quarter {
                        bar(angle, 0.905, 0.985, 0.022, mark)
                    } else {
                        dot(angle, 0.945, 0.032, mark)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A bolus as the watch draws it: a drop that fills with what is delivered (faBolusGarmin's `ClockBolus`).
private struct WatchBolusDrop: View {
    let filled: Double
    let plain: Bool
    var text: String?

    var body: some View {
        let tint = plain ? Color(white: 0.82) : Color(red: 0.37, green: 0.70, blue: 1)
        GeometryReader { g in
            ZStack {
                Outline().fill(.black)
                Outline().fill(tint.opacity(text == nil ? 1 : 0.6)).mask(alignment: .bottom) {
                    Rectangle().frame(height: g.size.height * filled)
                }
                Outline().stroke(tint, lineWidth: g.size.width * 0.06)
                if let text {
                    Text(verbatim: text).font(.system(size: g.size.width * 0.30, weight: .semibold))
                        .foregroundStyle(.white).offset(y: g.size.height * 0.17)
                }
            }
        }
    }

    private struct Outline: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            for i in 0...48 {
                let t = Double(i) * .pi / 24
                let point = CGPoint(
                    x: rect.midX + rect.width * 0.65 * sin(t) * pow(sin(t / 2), 1.5),
                    y: rect.midY - rect.height / 2 * cos(t))
                if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
            }
            p.closeSubpath()
            return p
        }
    }
}

/// The analog hands at 10:08, drawn as the watch draws them.
private struct WatchHandsPreview: View {
    let style: ClockHandsToken
    let second: Bool

    /// How far out each point of a hand's right side is, of its length, and how wide there, of its half width.
    private var outline: [(Double, Double)] {
        switch style {
        case .sword: return [(0, 0.62), (0.88, 1), (1, 0)]
        case .baton: return [(0, 0.62), (1, 0.62)]
        case .slim: return [(0, 0.30), (1, 0.30)]
        case .dauphine: return [(0, 0.45), (0.24, 1.15), (1, 0)]
        case .leaf: return [(0, 0.30), (0.25, 0.62), (0.48, 1), (0.62, 1.02), (0.78, 0.75), (0.92, 0.32), (1, 0)]
        }
    }

    var body: some View {
        // Read here: the canvas draws off the main actor.
        let outline = outline
        Canvas { context, size in
            let c = size.width / 2
            func hand(_ angle: Double, _ length: Double, _ half: Double) {
                func at(_ p: (Double, Double), _ side: Double) -> CGPoint {
                    let out = c * length * p.0
                    let wide = c * half * p.1 * side
                    return CGPoint(
                        x: c + out * sin(angle) + wide * cos(angle), y: c - out * cos(angle) + wide * sin(angle))
                }
                var path = Path()
                path.addLines(outline.map { at($0, 1) } + outline.reversed().map { at($0, -1) })
                path.closeSubpath()
                context.stroke(path, with: .color(.black), lineWidth: c * 0.03)
                context.fill(path, with: .color(style == .sword ? Color(white: 0.31) : .white))
                if style == .sword { context.stroke(path, with: .color(.white), lineWidth: c * 0.014) }
                if style == .dauphine {
                    var shade = Path()
                    shade.addLines(outline.map { at($0, 1) } + [CGPoint(x: c, y: c)])
                    context.fill(shade, with: .color(Color(white: 0.61)))
                }
            }
            hand((10 + 8.0 / 60) * .pi / 6, 0.56, 0.050)
            hand(8 * .pi / 30, 0.87, 0.034)
            let accent = Color(red: 1, green: 0.42, blue: 0.24)
            if second {
                let angle = 36 * Double.pi / 30
                var path = Path()
                path.move(to: CGPoint(x: c - c * 0.16 * sin(angle), y: c + c * 0.16 * cos(angle)))
                path.addLine(to: CGPoint(x: c + c * 0.985 * sin(angle), y: c - c * 0.985 * cos(angle)))
                context.stroke(path, with: .color(accent), lineWidth: c * 0.014)
            }
            for (radius, color) in [(0.055, second ? accent : .white), (0.02, .black)] {
                let r = c * radius
                context.fill(
                    Path(ellipseIn: CGRect(x: c - r, y: c - r, width: r * 2, height: r * 2)), with: .color(color))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension ClockItemToken {
    /// The mark the watch draws for it, shared with the rest of the app where there is one.
    var image: Image {
        switch self {
        case .reservoir: return StatusFigure.cartridge(level: example.level).symbol
        case .iob: return StatusFigure.activeInsulin.symbol
        case .basal: return StatusFigure.basal.symbol
        case .controlIQ: return StatusFigure.controlIQ(on: true).symbol
        case .lastBolus: return StatusFigure.bolus.symbol
        case .sensorStarted, .sensorLeft: return SensorFigure.generic.symbol
        default: return Image(systemName: symbol)
        }
    }
}
