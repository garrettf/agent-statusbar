import AppKit
import SwiftUI

/// Custom `NSPanel` that bypasses AppKit's automatic downward clamping below the menu bar,
/// allowing the pill to sit at the very top edge of the screen while still staying at
/// `level = mainMenu - 1` so the auto-hidden menu bar slides down cleanly over it.
private final class TopEdgePanel: NSPanel {
    /// When set (e.g. external OLED top-right mode), keeps `frame.maxX` pinned to this X coordinate
    /// even when `NSHostingView` auto-resizes the panel's width.
    var anchorRightX: CGFloat?

    override var canBecomeKey: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        var rect = frameRect
        if let anchorRightX {
            rect.origin.x = anchorRightX - rect.width
        }
        return rect
    }
}

/// Ensures buttons and clicks inside a non-activating `NSPanel` fire on the very first click
/// without requiring the app to become active first.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    var onMouseDown: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)? {
        didSet { updateTrackingAreas() }
    }
    private var hoverTrackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if let onMouseDown {
            onMouseDown()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
            self.hoverTrackingArea = nil
        }
        guard onHoverChanged != nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }
}

@MainActor
final class FloatingPanelController {
    private var barPanel: TopEdgePanel?
    private var barHostingView: NSHostingView<StatusBarView>?
    private var popoverPanel: TopEdgePanel?
    private var popoverHostingView: NSHostingView<CompactMatrixPopoverView>?
    private var driftStep = 0
    private var driftTimer: Timer?
    private var layoutTimer: Timer?
    private var unhideTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var appFocusObserver: NSObjectProtocol?
    private var outsideClickMonitor: Any?
    private var mouseMoveMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var isYieldingToMenuBar = false
    private let store: ProviderStore

    /// Above the invisible `MenuBarAgent` tracking strip (`25`) when the menu bar is hidden so clicks work.
    private static let activeTopLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    /// Strictly below the macOS menu bar (`24`) when the user triggers the menu bar at the top edge.
    private static let belowMenuBarLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)

    init(store: ProviderStore) {
        self.store = store
    }

    func start() {
        setupBarPanel()
        setupPopoverPanel()
        positionPanels()
        observeSystemEvents()
        installMenuBarYieldMonitors()
        startTimers()
    }

    func stop() {
        driftTimer?.invalidate()
        layoutTimer?.invalidate()
        unhideTimer?.invalidate()
        removeOutsideClickMonitor()
        removeMenuBarYieldMonitors()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let appFocusObserver { NSWorkspace.shared.notificationCenter.removeObserver(appFocusObserver) }
        popoverPanel?.close()
        barPanel?.close()
    }

    private func setupBarPanel() {
        let panel = makeFloatingPanel(rect: NSRect(x: 0, y: 0, width: 420, height: 28), level: Self.activeTopLevel)
        let rootView = StatusBarView(store: store)
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.onMouseDown = { [weak self] in
            self?.togglePopover()
        }
        hosting.onHoverChanged = { [weak self] hovered in
            guard let self else { return }
            let effective = hovered && !self.isYieldingToMenuBar && (self.barPanel?.isVisible ?? false)
            if self.store.isBarHovered != effective {
                self.store.isBarHovered = effective
            }
        }
        hosting.sizingOptions = [.minSize, .intrinsicContentSize]
        panel.contentView = hosting
        panel.orderFrontRegardless()
        self.barHostingView = hosting
        self.barPanel = panel
    }

    private func setupPopoverPanel() {
        let panel = makeFloatingPanel(rect: NSRect(x: 0, y: 0, width: 404, height: 190), level: Self.activeTopLevel)
        panel.hasShadow = true
        let rootView = CompactMatrixPopoverView(
            store: store,
            onDismiss: { [weak self] in
                self?.hidePopover()
            },
            onHideTemporarily: { [weak self] in
                self?.hideBarTemporarily(for: 15)
            }
        )
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.sizingOptions = [.minSize, .intrinsicContentSize]
        panel.contentView = hosting
        self.popoverHostingView = hosting
        self.popoverPanel = panel
    }

    private func makeFloatingPanel(rect: NSRect, level: NSWindow.Level) -> TopEdgePanel {
        let panel = TopEdgePanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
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
            barPanel.anchorRightX = nil
            let width = min(targetWidth, right.width - 12)
            let height = min(right.height, targetHeight)
            let y = right.minY + (right.height - height) / 2
            barPanel.setFrame(NSRect(x: right.minX + 6, y: y, width: width, height: height), display: true)

        case .externalOLED(let screenFrame):
            let drift = DisplayGeometry.oledDriftOffset(step: driftStep)
            let insetX = 12 + abs(drift.x)
            let insetY = 6 + abs(drift.y)
            let rightEdge = screenFrame.maxX - insetX
            barPanel.anchorRightX = rightEdge
            let width = min(targetWidth, screenFrame.width - 32)
            let x = rightEdge - width
            let y = screenFrame.maxY - targetHeight - insetY
            barPanel.setFrame(NSRect(x: x, y: y, width: width, height: targetHeight), display: true)
        }

        if store.isTemporarilyHidden {
            barPanel.orderOut(nil)
            if store.isBarHovered { store.isBarHovered = false }
        } else if store.isExternalOLED {
            if store.shouldShowBarOnExternalOLED() {
                barPanel.orderFrontRegardless()
            } else {
                barPanel.orderOut(nil)
                if store.isBarHovered { store.isBarHovered = false }
            }
        } else {
            barPanel.orderFrontRegardless()
        }

        if store.isPopoverVisible {
            positionPopoverRelativeToBar()
        }
    }

    /// Anchors the popover's right edge flush with `barPanel.frame.maxX` (and top-right on external OLED).
    private func positionPopoverRelativeToBar() {
        guard let barPanel, let popoverPanel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let fitting = popoverHostingView?.fittingSize ?? NSSize(width: 404, height: 186)
        let popSize = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))

        let x: CGFloat
        switch store.displayMode {
        case .externalOLED(let screenFrame):
            x = screenFrame.maxX - popSize.width - 12
        case .notchFlanks:
            x = max(screen.frame.minX + 8, min(barPanel.frame.maxX - popSize.width, screen.frame.maxX - popSize.width - 8))
        }
        let y = barPanel.frame.minY - popSize.height - 6
        popoverPanel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: popSize), display: true)
    }

    // MARK: - Click-to-Toggle Popover

    private func togglePopover() {
        if store.isPopoverVisible {
            hidePopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let popoverPanel else { return }
        store.isPopoverVisible = true
        positionPopoverRelativeToBar()
        popoverPanel.orderFrontRegardless()
        installOutsideClickMonitor()
    }

    private func hidePopover() {
        store.isPopoverVisible = false
        popoverPanel?.orderOut(nil)
        removeOutsideClickMonitor()
    }

    private func hideBarTemporarily(for seconds: TimeInterval) {
        hidePopover()
        store.hideTemporarily(for: seconds)
        positionPanels()
        unhideTimer?.invalidate()
        unhideTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.store.clearTemporaryHide()
                self?.positionPanels()
            }
        }
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.store.isPopoverVisible else { return }
                let mouseLoc = NSEvent.mouseLocation
                let inBar = self.barPanel?.frame.contains(mouseLoc) ?? false
                let inPopover = self.popoverPanel?.frame.contains(mouseLoc) ?? false
                if !inBar && !inPopover {
                    self.hidePopover()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    // MARK: - Dynamic Yield to Auto-Hide Menu Bar

    private func installMenuBarYieldMonitors() {
        removeMenuBarYieldMonitors()
        mouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            Task { @MainActor in
                self?.handleMouseMoved()
            }
        }
        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            Task { @MainActor in
                self?.handleMouseMoved()
            }
            return event
        }
    }

    private func handleMouseMoved() {
        evaluateMenuBarYield()
        evaluateBarHover()
    }

    private func evaluateBarHover() {
        let hovered: Bool
        if let barPanel, barPanel.isVisible, !isYieldingToMenuBar {
            hovered = barPanel.frame.contains(NSEvent.mouseLocation)
        } else {
            hovered = false
        }
        if store.isBarHovered != hovered {
            store.isBarHovered = hovered
        }
    }

    private func removeMenuBarYieldMonitors() {
        if let mouseMoveMonitor {
            NSEvent.removeMonitor(mouseMoveMonitor)
            self.mouseMoveMonitor = nil
        }
        if let localMouseMoveMonitor {
            NSEvent.removeMonitor(localMouseMoveMonitor)
            self.localMouseMoveMonitor = nil
        }
    }

    /// Yields immediately below the menu bar (`level = 23`, `ignoresMouseEvents = true`) when the
    /// cursor hits the top 2pt edge that triggers macOS's auto-hide menu bar; restores `level = 26`
    /// once the cursor drops back below the menu bar strip.
    private func evaluateMenuBarYield() {
        guard let barPanel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let mouseY = NSEvent.mouseLocation.y
        let topEdge = screen.frame.maxY
        let menuBarStripHeight: CGFloat = {
            if case .notchFlanks(_, let right) = store.displayMode {
                return max(right.height, 34)
            }
            return 34
        }()

        if !isYieldingToMenuBar {
            if mouseY >= topEdge - 2 {
                isYieldingToMenuBar = true
                barPanel.level = Self.belowMenuBarLevel
                barPanel.ignoresMouseEvents = true
                if store.isPopoverVisible {
                    hidePopover()
                }
            }
        } else {
            if mouseY < topEdge - menuBarStripHeight - 8 {
                isYieldingToMenuBar = false
                barPanel.level = Self.activeTopLevel
                barPanel.ignoresMouseEvents = false
            }
        }
    }

    // MARK: - System Observers & Timers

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

    private func startTimers() {
        driftTimer = Timer.scheduledTimer(withTimeInterval: 150, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if case .externalOLED = self.store.displayMode {
                    self.driftStep += 1
                    self.positionPanels()
                }
            }
        }
        layoutTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncBarSizeIfNeeded()
            }
        }
    }

    private func syncBarSizeIfNeeded() {
        guard let barPanel, let barHostingView else { return }
        let shouldBeVisible = !store.isTemporarilyHidden && (!store.isExternalOLED || store.shouldShowBarOnExternalOLED())
        if shouldBeVisible != barPanel.isVisible {
            positionPanels()
            return
        }
        guard shouldBeVisible else { return }

        let desiredW = max(40, ceil(barHostingView.fittingSize.width))
        let widthChanged = abs(barPanel.frame.width - desiredW) > 1
        var edgeDrifted = false
        if case .externalOLED(let screenFrame) = store.displayMode {
            let expectedMaxX = screenFrame.maxX - (12 + abs(DisplayGeometry.oledDriftOffset(step: driftStep).x))
            edgeDrifted = abs(barPanel.frame.maxX - expectedMaxX) > 1
        }
        if widthChanged || edgeDrifted {
            positionPanels()
        }
    }
}
