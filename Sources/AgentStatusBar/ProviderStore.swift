import Foundation
import Observation

@Observable
@MainActor
final class ProviderStore {
    var snapshots: [ProviderSnapshot]
    var displayMode: DisplayMode = .externalOLED(screenFrame: .zero)

    init() {
        let now = Date()
        self.snapshots = [
            ProviderSnapshot(
                provider: .claude,
                fiveHour: QuotaWindow(remainingPercent: 64, resetsAt: now.addingTimeInterval(2 * 3600 + 18 * 60)),
                weekly: QuotaWindow(remainingPercent: 41, resetsAt: now.addingTimeInterval(3 * 86400 + 5 * 3600)),
                runState: .running(startedAt: now.addingTimeInterval(-142), ownerBundleID: "com.mitchellh.ghostty"),
                lastUpdated: now
            ),
            ProviderSnapshot(
                provider: .codex,
                fiveHour: QuotaWindow(remainingPercent: 88, resetsAt: now.addingTimeInterval(4 * 3600 + 12 * 60)),
                weekly: QuotaWindow(remainingPercent: 72, resetsAt: now.addingTimeInterval(5 * 86400)),
                runState: .finishedUnread(duration: 94, finishedAt: now.addingTimeInterval(-35), ownerBundleID: "com.mitchellh.ghostty"),
                lastUpdated: now
            ),
            ProviderSnapshot(
                provider: .gemini,
                fiveHour: QuotaWindow(remainingPercent: 95, resetsAt: now.addingTimeInterval(3 * 3600 + 45 * 60)),
                weekly: QuotaWindow(remainingPercent: 80, resetsAt: now.addingTimeInterval(4 * 86400)),
                runState: .idle,
                lastUpdated: now
            )
        ]
    }

    /// Clears any `finishedUnread` badge when the user switches back to the owning app.
    func handleApplicationActivated(bundleID: String?) {
        guard let bundleID else { return }
        for idx in snapshots.indices {
            if case .finishedUnread(_, _, let owner) = snapshots[idx].runState,
               owner == bundleID {
                snapshots[idx].runState = .idle
            }
        }
    }
}
