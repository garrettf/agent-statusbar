import AppKit
import SwiftUI

@MainActor
final class FloatingPanelController {
    private var panel: NSPanel?
    private var driftStep = 0
    private var driftTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var appFocusObserver: NSObjectProtocol?
    private let store: ProviderStore

    init(store: ProviderStore) {
        self.store = store
    }

    func start() {
        setupPanel()
        positionPanel()
        observeSystemEvents()
        startDriftTimer()
    }

    func stop() {
        driftTimer?.invalidate()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let appFocusObserver { NSWorkspace.shared.notificationCenter.removeObserver(appFocusObserver) }
        panel?.close()
    }

    private func setupPanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]

        let rootView = PlaceholderStatusView(store: store)
        panel.contentView = NSHostingView(rootView: rootView)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func positionPanel() {
        guard let panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let mode = DisplayGeometry.resolveMode(for: screen)
        store.displayMode = mode

        switch mode {
        case .notchFlanks(_, let right):
            // Anchor inside the right notch flank by default; final layout TBD after UI review.
            let width = min(right.width - 12, 340)
            let frame = NSRect(
                x: right.minX + 6,
                y: right.minY,
                width: width,
                height: right.height
            )
            panel.setFrame(frame, display: true)

        case .externalOLED(let screenFrame):
            let drift = DisplayGeometry.oledDriftOffset(step: driftStep)
            let width: CGFloat = 280
            let height: CGFloat = 28
            let x = screenFrame.midX - (width / 2) + drift.x
            let y = screenFrame.maxY - height - 8 - drift.y
            panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        }
    }

    private func observeSystemEvents() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.positionPanel()
            }
        }

        appFocusObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor in
                self?.store.handleApplicationActivated(bundleID: bundleID)
            }
        }
    }

    private func startDriftTimer() {
        driftTimer = Timer.scheduledTimer(withTimeInterval: 150, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if case .externalOLED = self.store.displayMode {
                    self.driftStep += 1
                    self.positionPanel()
                }
            }
        }
    }
}
