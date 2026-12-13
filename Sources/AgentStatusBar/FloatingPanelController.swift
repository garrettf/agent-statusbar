import AppKit
import SwiftUI

@MainActor
final class FloatingPanelController {
    private var barPanel: NSPanel?
    private var barHostingView: NSHostingView<StatusBarView>?
    private var popoverPanel: NSPanel?
    private var driftStep = 0
    private var driftTimer: Timer?
    private var layoutTimer: Timer?
    private var closeGraceWorkItem: DispatchWorkItem?
    private var isHoveringBar = false
    private var isHoveringPopover = false
    private var screenObserver: NSObjectProtocol?
    private var appFocusObserver: NSObjectProtocol?
    private let store: ProviderStore

    init(store: ProviderStore) {
        self.store = store
    }

    func start() {
        setupBarPanel()
        setupPopoverPanel()
        positionPanels()
        observeSystemEvents()
        startDriftTimer()
    }

    func stop() {
        driftTimer?.invalidate()
        layoutTimer?.invalidate()
        closeGraceWorkItem?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let appFocusObserver { NSWorkspace.shared.notificationCenter.removeObserver(appFocusObserver) }
        popoverPanel?.close()
        barPanel?.close()
    }

    private func setupBarPanel() {
        let panel = makeFloatingPanel(rect: NSRect(x: 0, y: 0, width: 420, height: 28))
        let rootView = StatusBarView(store: store) { [weak self] hovering in
            self?.handleBarHover(hovering)
        }
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [.minSize, .intrinsicContentSize]
        panel.contentView = hosting
        panel.orderFrontRegardless()
        self.barHostingView = hosting
        self.barPanel = panel
    }

    private func setupPopoverPanel() {
        let panel = makeFloatingPanel(rect: NSRect(x: 0, y: 0, width: 428, height: 220))
        panel.level = .popUpMenu
        let rootView = CompactMatrixPopoverView(store: store) { [weak self] hovering in
            self?.handlePopoverHover(hovering)
        }
        panel.contentView = NSHostingView(rootView: rootView)
        self.popoverPanel = panel
    }

    private func makeFloatingPanel(rect: NSRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: rect,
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
        return panel
    }

    private func positionPanels() {
        guard let barPanel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let mode = DisplayGeometry.resolveMode(for: screen)
        store.displayMode = mode

        let fitting = barHostingView?.fittingSize ?? NSSize(width: 420, height: 26)
        let targetHeight = max(24, ceil(fitting.height))
        let targetWidth = max(40, ceil(fitting.width))

        switch mode {
        case .notchFlanks(_, let right):
            let width = min(targetWidth, right.width - 12)
            let height = min(right.height, targetHeight)
            let y = right.minY + (right.height - height) / 2
            barPanel.setFrame(NSRect(x: right.minX + 6, y: y, width: width, height: height), display: true)

        case .externalOLED(let screenFrame):
            let drift = DisplayGeometry.oledDriftOffset(step: driftStep)
            let width = min(targetWidth, screenFrame.width - 32)
            let x = screenFrame.midX - (width / 2) + drift.x
            let y = screenFrame.maxY - targetHeight - 6 - drift.y
            barPanel.setFrame(NSRect(x: x, y: y, width: width, height: targetHeight), display: true)
        }

        positionPopoverRelativeToBar()
    }

    private func positionPopoverRelativeToBar() {
        guard let barPanel, let popoverPanel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let popSize = NSSize(width: 428, height: 196)
        var x = barPanel.frame.maxX - popSize.width
        x = max(screen.frame.minX + 8, min(x, screen.frame.maxX - popSize.width - 8))
        let y = barPanel.frame.minY - popSize.height - 6
        popoverPanel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: popSize), display: true)
    }

    // MARK: - Hover Popover Lifecycle

    private func handleBarHover(_ hovering: Bool) {
        isHoveringBar = hovering
        if hovering {
            cancelCloseGrace()
            showPopover()
        } else {
            scheduleCloseIfNotHovered()
        }
    }

    private func handlePopoverHover(_ hovering: Bool) {
        isHoveringPopover = hovering
        if hovering {
            cancelCloseGrace()
        } else {
            scheduleCloseIfNotHovered()
        }
    }

    private func showPopover() {
        guard let popoverPanel else { return }
        positionPopoverRelativeToBar()
        store.isPopoverVisible = true
        popoverPanel.orderFrontRegardless()
    }

    private func scheduleCloseIfNotHovered() {
        cancelCloseGrace()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isHoveringBar, !self.isHoveringPopover else { return }
            self.store.isPopoverVisible = false
            self.popoverPanel?.orderOut(nil)
        }
        closeGraceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    private func cancelCloseGrace() {
        closeGraceWorkItem?.cancel()
        closeGraceWorkItem = nil
    }

    // MARK: - System Observers

    private func observeSystemEvents() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.positionPanels()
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
                    self.positionPanels()
                }
            }
        }
        // Keep panel frame synced with intrinsic SwiftUI content size as quotas/timers change.
        layoutTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncBarSizeIfNeeded()
            }
        }
    }

    private func syncBarSizeIfNeeded() {
        guard let barPanel, let fitting = barHostingView?.fittingSize else { return }
        let desiredW = max(1, ceil(fitting.width))
        if abs(barPanel.frame.width - desiredW) > 1 {
            positionPanels()
        }
    }
}
