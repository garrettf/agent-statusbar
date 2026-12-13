import AppKit
import SwiftUI

@main
@MainActor
final class AgentStatusBarApp: NSObject, NSApplicationDelegate {
    private let store = ProviderStore()
    private var panelController: FloatingPanelController?

    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-screenshots"), idx + 1 < args.count {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            ScreenshotRenderer.render(to: args[idx + 1])
            return
        }

        let app = NSApplication.shared
        let delegate = AgentStatusBarApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.start()
        let controller = FloatingPanelController(store: store)
        controller.start()
        self.panelController = controller
    }

    func applicationWillTerminate(_ notification: Notification) {
        panelController?.stop()
        store.stop()
    }
}
