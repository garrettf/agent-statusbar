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
