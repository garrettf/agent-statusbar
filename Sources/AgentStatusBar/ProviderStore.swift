import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class ProviderStore {
    var snapshots: [ProviderSnapshot]
    var displayMode: DisplayMode = .externalOLED(screenFrame: .zero)
    var isPopoverVisible: Bool = false
    var isRefreshing: Bool = false
    var lastQuotaSync: Date?
    var lastFetchError: String?
    var refreshIntervalSeconds: TimeInterval

    private let fetcher = CodexBarQuotaFetcher()
    private var hookServer: LocalHookServer?
    private var codexTracker: CodexAppServerTracker?
    private var quotaTimer: Timer?
    private var claudeSessionStarts: [String: SessionStartRecord] = [:]
    private var antigravitySessionStarts: [String: SessionStartRecord] = [:]

    init() {
        self.refreshIntervalSeconds = StatePersistence.loadRefreshInterval()

        if let restored = StatePersistence.loadState() {
            // Preserve canonical provider order while restoring persisted quotas & run states.
            let byProvider = Dictionary(uniqueKeysWithValues: restored.snapshots.map { ($0.provider, $0) })
            let now = Date()
            self.snapshots = AgentProvider.allCases.map { provider in
                byProvider[provider] ?? ProviderSnapshot(provider: provider, fiveHour: nil, weekly: nil, runState: .idle, lastUpdated: now)
            }
            self.lastQuotaSync = restored.lastQuotaSync
            self.claudeSessionStarts = restored.claudeSessionStarts
            self.antigravitySessionStarts = restored.antigravitySessionStarts
        } else {
            let now = Date()
            self.snapshots = AgentProvider.allCases.map {
                ProviderSnapshot(provider: $0, fiveHour: nil, weekly: nil, runState: .idle, lastUpdated: now)
            }
        }
    }

    var isExternalOLED: Bool {
        if case .externalOLED = displayMode { return true }
        return false
    }

    var hasUnread: Bool {
        snapshots.contains {
            if case .finishedUnread = $0.runState { return true }
            return false
        }
    }

    var formattedRefreshInterval: String {
        let secs = Int(refreshIntervalSeconds)
        if secs % 60 == 0 {
            return "\(secs / 60)m"
        }
        return "\(secs)s"
    }

    /// On built-in notch screens, show all 3 providers.
    /// On external OLED screens, show only attention-worthy providers (running, unread, or low quota <= 20%),
    /// or all 3 while the user is actively hovering/peeking.
    var visibleBarSnapshots: [ProviderSnapshot] {
        guard isExternalOLED, !isPopoverVisible else { return snapshots }
        return snapshots.filter { snap in
            if snap.runState.isAttentionWorthy { return true }
            if let pct = snap.fiveHour?.remainingPercent, pct <= 20 { return true }
            return false
        }
    }

    func start() {
        startHookServer()
        startCodexTracker()
        Task { await refreshQuotas() }
        rescheduleQuotaTimer()
    }

    func stop() {
        persistState()
        quotaTimer?.invalidate()
        hookServer?.stop()
        codexTracker?.stop()
    }

    func cycleRefreshInterval() {
        let presets = StatePersistence.refreshIntervalPresets
        if let idx = presets.firstIndex(of: refreshIntervalSeconds) {
            setRefreshInterval(presets[(idx + 1) % presets.count])
        } else {
            setRefreshInterval(presets.first(where: { $0 > refreshIntervalSeconds }) ?? presets[0])
        }
    }

    func setRefreshInterval(_ seconds: TimeInterval) {
        refreshIntervalSeconds = max(10, seconds)
        StatePersistence.saveRefreshInterval(refreshIntervalSeconds)
        rescheduleQuotaTimer()
    }

    private func rescheduleQuotaTimer() {
        quotaTimer?.invalidate()
        quotaTimer = Timer.scheduledTimer(withTimeInterval: refreshIntervalSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshQuotas()
            }
        }
    }

    /// Fetches all 3 providers in parallel so Codex (~1s) and Gemini (~2s) paint immediately
    /// without waiting for Claude's CLI probe (~8s).
    func refreshQuotas() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        lastFetchError = nil

        await withTaskGroup(of: (AgentProvider, Result<ProviderQuotaResult?, Error>).self) { group in
            for provider in AgentProvider.allCases {
                let fetcher = self.fetcher
                group.addTask {
                    do {
                        let res = try await fetcher.fetchProvider(provider)
                        return (provider, .success(res))
                    } catch {
                        return (provider, .failure(error))
                    }
                }
            }

            for await (_, result) in group {
                switch result {
                case .success(let quota?):
                    apply(quota: quota)
                    lastQuotaSync = Date()
                case .success(nil):
                    break
                case .failure(let error):
                    lastFetchError = error.localizedDescription
                }
            }
        }

        isRefreshing = false
        persistState()
    }

    private func apply(quota: ProviderQuotaResult) {
        guard let idx = snapshots.firstIndex(where: { $0.provider == quota.provider }) else { return }
        snapshots[idx].fiveHour = quota.fiveHour
        snapshots[idx].weekly = quota.weekly
        snapshots[idx].lastUpdated = quota.updatedAt
    }

    // MARK: - Live Activity Trackers

    private func startHookServer() {
        let server = LocalHookServer { [weak self] event in
            Task { @MainActor in
                self?.handleHookEvent(event)
            }
        }
        server.start()
        self.hookServer = server
    }

    private func startCodexTracker() {
        let tracker = CodexAppServerTracker { [weak self] newState in
            Task { @MainActor in
                guard let self else { return }
                // Preserve a persisted unread badge if Codex hydration reports idle on launch.
                if case .idle = newState,
                   let current = self.snapshots.first(where: { $0.provider == .codex })?.runState,
                   case .finishedUnread = current {
                    return
                }
                self.updateRunState(for: .codex, to: newState)
            }
        }
        tracker.start()
        self.codexTracker = tracker
    }

    private func handleHookEvent(_ event: HookEvent) {
        let now = Date()
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        switch event.provider {
        case .claude:
            switch event.eventName {
            case "UserPromptSubmit":
                claudeSessionStarts[event.sessionID] = SessionStartRecord(startedAt: now, ownerBundleID: frontmostBundleID)
                updateRunState(for: .claude, to: .running(startedAt: now, ownerBundleID: frontmostBundleID))
            case "PreToolUse":
                // Catch mid-turn Claude sessions (e.g. after app restart or long-running tool chains).
                if claudeSessionStarts[event.sessionID] == nil {
                    claudeSessionStarts[event.sessionID] = SessionStartRecord(startedAt: now, ownerBundleID: frontmostBundleID)
                }
                let info = claudeSessionStarts[event.sessionID]
                updateRunState(
                    for: .claude,
                    to: .running(startedAt: info?.startedAt ?? now, ownerBundleID: info?.ownerBundleID ?? frontmostBundleID)
                )
            case "Notification":
                let info = claudeSessionStarts[event.sessionID]
                updateRunState(
                    for: .claude,
                    to: .waitingApproval(startedAt: info?.startedAt ?? now, ownerBundleID: info?.ownerBundleID ?? frontmostBundleID)
                )
            case "Stop":
                let info = claudeSessionStarts.removeValue(forKey: event.sessionID)
                let duration = info.map { now.timeIntervalSince($0.startedAt) } ?? 0
                if let owner = info?.ownerBundleID, owner == frontmostBundleID {
                    updateRunState(for: .claude, to: .idle)
                } else {
                    updateRunState(for: .claude, to: .finishedUnread(duration: duration, finishedAt: now, ownerBundleID: info?.ownerBundleID))
                }
            case "SessionEnd":
                claudeSessionStarts.removeValue(forKey: event.sessionID)
                if claudeSessionStarts.isEmpty {
                    updateRunState(for: .claude, to: .idle)
                }
            default:
                break
            }

        case .gemini:
            switch event.eventName {
            case "PreInvocation":
                if antigravitySessionStarts[event.sessionID] == nil {
                    antigravitySessionStarts[event.sessionID] = SessionStartRecord(startedAt: now, ownerBundleID: frontmostBundleID)
                }
                let info = antigravitySessionStarts[event.sessionID]
                updateRunState(
                    for: .gemini,
                    to: .running(startedAt: info?.startedAt ?? now, ownerBundleID: info?.ownerBundleID ?? frontmostBundleID)
                )
            case "Stop":
                let info = antigravitySessionStarts.removeValue(forKey: event.sessionID)
                let duration = info.map { now.timeIntervalSince($0.startedAt) } ?? 0
                if let owner = info?.ownerBundleID, owner == frontmostBundleID {
                    updateRunState(for: .gemini, to: .idle)
                } else {
                    updateRunState(
                        for: .gemini,
                        to: .finishedUnread(duration: duration, finishedAt: now, ownerBundleID: info?.ownerBundleID)
                    )
                }
            default:
                break
            }

        case .codex:
            break
        }
    }

    private func updateRunState(for provider: AgentProvider, to state: AgentRunState) {
        guard let idx = snapshots.firstIndex(where: { $0.provider == provider }) else { return }
        snapshots[idx].runState = state
        persistState()
    }

    private func persistState() {
        let state = PersistedAppState(
            snapshots: snapshots,
            lastQuotaSync: lastQuotaSync,
            claudeSessionStarts: claudeSessionStarts,
            antigravitySessionStarts: antigravitySessionStarts
        )
        StatePersistence.saveState(state)
    }

    // MARK: - Focus & Unread Clearing

    func handleApplicationActivated(bundleID: String?) {
        guard let bundleID else { return }
        var changed = false
        for idx in snapshots.indices {
            if case .finishedUnread(_, _, let owner) = snapshots[idx].runState {
                if owner == nil || owner == bundleID {
                    snapshots[idx].runState = .idle
                    changed = true
                }
            }
        }
        if changed { persistState() }
    }

    func activateOrMarkRead(provider: AgentProvider) {
        guard let idx = snapshots.firstIndex(where: { $0.provider == provider }) else { return }
        let bundleToActivate: String?
        switch snapshots[idx].runState {
        case .running(_, let owner), .waitingApproval(_, let owner):
            bundleToActivate = owner
        case .finishedUnread(_, _, let owner):
            bundleToActivate = owner
            snapshots[idx].runState = .idle
            persistState()
        case .idle:
            bundleToActivate = nil
        }

        if let bundleID = bundleToActivate,
           let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) {
            app.activate()
        }
    }

    func markAllRead() {
        codexTracker?.clearUnread()
        for idx in snapshots.indices {
            if case .finishedUnread = snapshots[idx].runState {
                snapshots[idx].runState = .idle
            }
        }
        persistState()
    }
}
