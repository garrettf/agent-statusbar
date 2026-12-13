import AppKit
import SwiftUI

/// Renders 2x Retina PNG screenshots of the real SwiftUI views into a target directory
/// (`swift run AgentStatusBar --render-screenshots docs`) for documentation.
@MainActor
enum ScreenshotRenderer {
    static func render(to outputDir: String) {
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let now = Date()
        let store = ProviderStore(demoSnapshots: [
            ProviderSnapshot(
                provider: .claude,
                fiveHour: QuotaWindow(remainingPercent: 64, resetsAt: now.addingTimeInterval(2 * 3600 + 18 * 60)),
                weekly: QuotaWindow(remainingPercent: 88, resetsAt: now.addingTimeInterval(4 * 86400 + 23 * 3600)),
                runState: .running(startedAt: now.addingTimeInterval(-102), ownerBundleID: nil),
                lastUpdated: now
            ),
            ProviderSnapshot(
                provider: .codex,
                fiveHour: QuotaWindow(remainingPercent: 89, resetsAt: now.addingTimeInterval(4 * 3600 + 44 * 60)),
                weekly: QuotaWindow(remainingPercent: 86, resetsAt: now.addingTimeInterval(6 * 86400 + 12 * 3600)),
                runState: .finishedUnread(duration: 74, finishedAt: now.addingTimeInterval(-18), ownerBundleID: nil),
                lastUpdated: now
            ),
            ProviderSnapshot(
                provider: .gemini,
                fiveHour: QuotaWindow(remainingPercent: 85, resetsAt: now.addingTimeInterval(2 * 3600 + 59 * 60)),
                weekly: QuotaWindow(remainingPercent: 92, resetsAt: now.addingTimeInterval(5 * 86400 + 3600)),
                runState: .idle,
                lastUpdated: now
            )
        ], now: now)

        // 1. Bar screenshot on dark MacBook top-edge backdrop
        let barCanvas = ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0x05 / 255.0, green: 0x05 / 255.0, blue: 0x06 / 255.0))
            StatusBarView(store: store)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
        }
        .fixedSize()
        savePNG(view: barCanvas, to: dirURL.appendingPathComponent("bar.png"))

        // 2. Compact Matrix popover screenshot
        let popoverCanvas = ZStack {
            CompactMatrixPopoverView(store: store, onDismiss: {})
                .padding(20)
        }
        .fixedSize()
        savePNG(view: popoverCanvas, to: dirURL.appendingPathComponent("popover.png"))
    }

    private static func savePNG<V: View>(view: V, to url: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 4.0
        guard let cgImage = renderer.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url, options: .atomic)
    }
}
