import PhoneApp
import RemoteHost
import RemoteProtocol
import SwiftUI

/// What the watch app's clock screen shows around the time and glucose. Not the complications other watch faces
/// show, which are `WatchComplicationsSettingsView`'s.
struct WatchClockSettingsView: View {
    @Bindable var settings: AppSettings
    @State private var editing: ClockPlaceToken?

    var body: some View {
        Form {
            Section {
                WatchClockPreview(clock: settings.watchClock) { editing = $0 }
                    .frame(maxWidth: 280).frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("Example values. Tap a place to change it. An old value shows as “--” on the watch.")
            }
            if !settings.watchScreenOrder.contains(WatchScreen.clock.rawValue) {
                Section {
                    Button("Show the clock screen on the watch") {
                        settings.watchScreenOrder.append(WatchScreen.clock.rawValue)
                    }
                } footer: {
                    Text("The watch doesn't show its clock screen now. This adds it after your other screens.")
                }
            }
            Section("Places") {
                ForEach(ClockPlaceToken.allCases, id: \.self) { place in
                    NavigationLink {
                        WatchClockPlaceView(settings: settings, place: place)
                    } label: {
                        LabeledContent(place.label, value: settings.watchClock.item(at: place)?.label ?? "Nothing")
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
                Text(
                    "Low and empty keep their warning colors. faBolus knows a Mobi's cartridge size; on a t:slim, choose the amount you usually fill, or the reservoir shows without a level."
                )
            }
            Section {
                Button("Use the suggested layout") { settings.watchClock.places = WatchClockChoices.suggested }
                Button("Show only the date") { settings.watchClock.places = WatchClockPreferences().places }
            }
        }
        .navigationTitle("Clock screen")
        .navigationDestination(item: $editing) { WatchClockPlaceView(settings: settings, place: $0) }
    }
}

/// One place of the clock screen: nothing, or a value and how it is drawn.
struct WatchClockPlaceView: View {
    @Bindable var settings: AppSettings
    let place: ClockPlaceToken

    private var item: ClockItemToken? { settings.watchClock.item(at: place) }

    var body: some View {
        Form {
            if let item {
                Section {
                    Picker("Style", selection: style) {
                        ForEach(place.styles(for: item), id: \.self) { Text($0.label(line: place.isLine)).tag($0) }
                    }
                } footer: {
                    if let level = item.level, !place.isLine {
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
                Section(group.title) { ForEach(group.items, id: \.self) { choice($0) } }
            }
        }
        .navigationTitle(place.label)
    }

    private var style: Binding<ClockStyleToken> {
        Binding(
            get: { settings.watchClock.style(at: place) }, set: { settings.watchClock.setStyle($0, at: place) })
    }

    private func choice(_ option: ClockItemToken?) -> some View {
        Button {
            settings.watchClock.show(option, at: place)
        } label: {
            HStack {
                Label(option?.label ?? "Nothing", systemImage: option?.symbol ?? "circle.dashed")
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
    var select: ((ClockPlaceToken) -> Void)?

    private struct Spot {
        var x: CGFloat
        var y: CGFloat
        var radius: CGFloat
    }

    private var corners: Bool {
        [ClockPlaceToken.topLeft, .topRight, .bottomLeft, .bottomRight].contains { clock.item(at: $0) != nil }
    }

    /// As fractions of the screen. With every corner empty, their outlines keep clear of the time.
    private func spot(_ place: ClockPlaceToken) -> Spot {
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
                Text(verbatim: "10:08").font(.system(size: w * 0.235)).foregroundStyle(.white)
                    .position(x: w / 2, y: w * (corners ? 0.405 : 0.35))
                Text(verbatim: "124").font(.system(size: w * 0.13)).foregroundStyle(.green)
                    .position(x: w / 2, y: w * (corners ? 0.625 : 0.62))
                Text(verbatim: "2 min ago").font(.system(size: w * 0.062)).foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, w * 0.04).padding(.vertical, w * 0.008)
                    .background(Capsule().fill(.white.opacity(0.15)))
                    .position(x: w / 2, y: w * (corners ? 0.77 : 0.79))
                ForEach(ClockPlaceToken.allCases, id: \.self) { place in
                    let s = spot(place)
                    Button {
                        select?(place)
                    } label: {
                        content(place, radius: s.radius * w, width: w)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(place.label)
                    .accessibilityValue(clock.item(at: place)?.label ?? "Nothing")
                    .position(x: s.x * w, y: s.y * w)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .dynamicTypeSize(.medium)
    }

    @ViewBuilder private func content(_ place: ClockPlaceToken, radius: CGFloat, width w: CGFloat) -> some View {
        if let item = clock.item(at: place) {
            if place.isLine { line(item, place, w) } else { circle(item, clock.style(at: place), radius) }
        } else if place.isLine {
            RoundedRectangle(cornerRadius: w * 0.03).strokeBorder(Self.empty, style: Self.dashes)
                .frame(width: w * 0.3, height: w * 0.075).contentShape(Rectangle())
        } else {
            Circle().strokeBorder(Self.empty, style: Self.dashes).frame(width: radius * 2, height: radius * 2)
                .contentShape(Circle())
        }
    }

    private func line(_ item: ClockItemToken, _ place: ClockPlaceToken, _ w: CGFloat) -> some View {
        HStack(spacing: w * 0.015) {
            if clock.style(at: place) != .value, item.letters == nil {
                Image(systemName: item.symbol).foregroundStyle(tint(item))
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
                            Image(systemName: item.symbol).font(.system(size: r * iconScale(style)))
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
        case .value, .both, .plain: return 0.5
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
