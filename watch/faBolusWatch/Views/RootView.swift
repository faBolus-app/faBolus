import RemoteClient
import RemoteProtocol
import SwiftUI
import WatchContent

/// The screens the phone chose, one above the other, with whatever needs the user over them: the bolus being entered, a
/// request that needs an answer, an alert's card and the banner. Which is up is `WatchFlow`'s.
struct RootView: View {
    @Bindable var flow: WatchFlow
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        ZStack {
            // Taken away while covered: the Crown would still turn its pages, unseen.
            if isDimmed || !isCovered {
                TabView(selection: $flow.screen) {
                    ForEach(flow.screenOrder, id: \.self) { ScreenView(flow: flow, screen: $0).tag($0) }
                }
                .tabViewStyle(.verticalPage)
            }
            // With the wrist down only the reading shows: what could be tapped, or was going on, isn't drawn as if it were
            // still so. Hidden rather than taken away, so what was being chosen is there when the wrist comes up.
            overlays.opacity(isDimmed ? 0 : 1)
        }
        .onChange(of: flow.screen) { flow.client.acted() }
    }

    private var isCovered: Bool {
        flow.step != nil || flow.showsRequest || flow.client.review != nil || flow.card != nil
    }

    @ViewBuilder private var overlays: some View {
        // What is beneath a card keeps its place and takes nothing.
        Group {
            if flow.step != nil { cover { BolusFlowView(flow: flow) } }
            if let review = flow.client.review { cover { ReviewView(flow: flow, review: review) } }
            if flow.showsRequest, let sent = flow.client.sent { cover { RequestView(flow: flow, sent: sent) } }
        }
        .disabled(flow.card != nil)
        .accessibilityHidden(flow.card != nil)
        if let card = flow.card { cover { AlertCardView(flow: flow, card: card) } }
        if let message = flow.banner.shown { BannerView(message: message) { flow.closeBanner() } }
    }

    private func cover(@ViewBuilder _ content: () -> some View) -> some View {
        content().background(Color.black.ignoresSafeArea())
    }
}

struct ScreenView: View {
    let flow: WatchFlow
    let screen: ScreenToken

    var body: some View {
        switch screen {
        case .glance, .clock: GlanceView(flow: flow, showsBolus: true)
        case .glucose: GlanceView(flow: flow, showsBolus: false)
        case .bolusOnly: BolusOnlyView(flow: flow)
        case .alerts: AlertsView(flow: flow)
        case .history: HistoryView(flow: flow)
        case .details: DetailsView(flow: flow)
        }
    }
}

/// A screen over the others, with its way back in the corner beside the time.
struct CoverFrame<Content: View>: View {
    let title: String
    /// `nil` when it can't be closed, only answered.
    let close: (() -> Void)?
    var symbol = "xmark"
    var closeLabel = "Close"
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(title)
                .toolbar {
                    if let close {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(closeLabel, systemImage: symbol, action: close).labelStyle(.iconOnly)
                        }
                    }
                }
        }
    }
}

/// The room a screen has. The smallest watch has less than half the largest's, and larger text takes more of it.
enum Room {
    case roomy, compact
    /// Even the compact one doesn't fit: it scrolls, so nothing in it needs to be cut short.
    case scrolling
}

/// The content as it is where that fits, closer together where it doesn't, and scrolling where that doesn't either.
struct FitOrScroll<Content: View, Footer: View>: View {
    @ViewBuilder let content: (Room) -> Content
    /// Stays in sight under content that scrolls.
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 4) {
            ViewThatFits(in: .vertical) {
                content(.roomy)
                content(.compact)
                ScrollView { content(.scrolling) }
            }
            .frame(maxHeight: .infinity)
            footer
        }
        .padding(.bottom, 6)
        .ignoresSafeArea(.container, edges: .bottom)
    }
}

extension FitOrScroll where Footer == EmptyView {
    init(@ViewBuilder content: @escaping (Room) -> Content) { self.init(content: content) { EmptyView() } }
}

extension View {
    /// One line that shrinks as far as it must: a dose cut short reads as another dose.
    func neverCut() -> some View { lineLimit(1).minimumScaleFactor(0.25) }
}

extension String {
    /// Never broken between a number and its unit.
    var withUnitsKept: String {
        replacing(#/(\d) (U|h|min)\b/#) { "\($0.output.1)\u{A0}\($0.output.2)" }
    }
}

/// What the user has to know at once. A note goes by itself; a warning covers the screen until it's tapped away.
struct BannerView: View {
    let message: Banner.Message
    let close: () -> Void

    var body: some View {
        if message.isWarning {
            Button(action: close) {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill").font(.title3)
                    // Never cut short: it says what to do.
                    ViewThatFits(in: .vertical) {
                        Text(message.text).font(.headline)
                        Text(message.text).font(.system(size: 15, weight: .semibold))
                        Text(message.text).font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white).layoutPriority(1)
                    Text("Tap to close").font(.caption2).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(Color(red: 0.23, green: 0.13, blue: 0), in: .rect(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.orange, lineWidth: 2) }
            }
            .buttonStyle(.plain)
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.7))
        } else {
            Button(action: close) {
                Text(message.text).font(.caption).multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color(white: 0.15), in: .rect(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.indigo, lineWidth: 1.5) }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
        }
    }
}
