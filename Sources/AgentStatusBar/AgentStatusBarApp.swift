import AppKit
import SwiftUI

@main
@MainActor
final class AgentStatusBarApp: NSObject, NSApplicationDelegate {
    private let store = ProviderStore()
    private var panelController: FloatingPanelController?

    static func main() {
        let app = NSApplication.shared
        let delegate = AgentStatusBarApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = FloatingPanelController(store: store)
        controller.start()
        self.panelController = controller
    }
}

/// Minimal placeholder view until UI variant is chosen.
struct PlaceholderStatusView: View {
    let store: ProviderStore

    var body: some View {
        HStack(spacing: 10) {
            ForEach(store.snapshots) { snap in
                HStack(spacing: 4) {
                    Text(snap.provider.shortName)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    if let pct = snap.fiveHour?.remainingPercent {
                        Text("\(pct)%")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.black.opacity(0.75), in: Capsule())
        .foregroundStyle(.white)
    }
}
