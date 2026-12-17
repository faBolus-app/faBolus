import SwiftUI
import faBolusCore
import faBolusDesign

/// The full-screen message for a malfunction on a pump with no screen, as Tandem's Mobi app shows one: the
/// pump can't operate, which part failed, Tandem's code and the support number to call. Close stops its alarm;
/// the malfunction stays in the Alerts tab while the pump reports it. Nothing is sent to the pump.
struct MalfunctionScreen: View {
    let alert: PumpAlert
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.octagon.fill").font(.system(size: 56)).foregroundStyle(AppTheme.low)
                    .accessibilityHidden(true)
                Text(PumpMalfunctionCopy.screenTitle).font(.largeTitle).bold().multilineTextAlignment(.center)
                Text(PumpMalfunctionCopy.screenSubtitle).font(.title3).multilineTextAlignment(.center)
                Text(alert.detail).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // Tandem's code, which its support asks for; read from the pump just after the malfunction.
                if let code = alert.faultCode {
                    Text("Code \(code)").font(.title3.monospaced())
                }
                if let url = PumpMalfunctionCopy.supportPhoneURL {
                    Link(destination: url) {
                        Label("Call \(PumpMalfunctionCopy.supportPhone)", systemImage: "phone.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                }
                Button("Close", action: close).buttonStyle(.bordered).controlSize(.large)
            }
            .padding(24)
            .padding(.top, 40)
        }
        .interactiveDismissDisabled()
    }
}
