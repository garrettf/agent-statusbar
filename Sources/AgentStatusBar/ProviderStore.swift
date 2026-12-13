import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class ProviderStore {
    var snapshots: [ProviderSnapshot]
    var displayMode: DisplayMode = .externalOLED(screenFrame: .zero)
    var isPopoverVisible: Bool = false
    var isBarHovered: Bool = false
    var hiddenUntil: Date?
    var isRefreshing: Bool = false
    var lastQuotaSync: Date?
    var lastActivityDate: Date?
    var lastFetchError: String?
    var refreshIntervalSeconds: TimeInterval

    /// Keep the external OLED bar visible for 5 minutes after the last agent activity finishes.
    private static let externalOLEDGraceSeconds: TimeInterval = 5 * 60

    private let fetcher = CodexBarQuotaFetcher()
    private var hookServer: LocalHookServer?
    private var quotaTimer: Timer?
    private var claudeSessionStarts: [String: SessionStartRecord] = [:]
    private var codexSessionStarts: [String: SessionStartRecord] = [:]
    private var antigravitySessionStarts: [String: SessionStartRecord] = [:]

    /// Demo-only initializer for deterministic screenshot rendering (no disk persistence or network).
    init(demoSnapshots: [ProviderSnapshot], now: Date = .now) {
        self.refreshIntervalSeconds = 90
        self.snapshots = demoSnapshots
        self.lastQuotaSync = now.addingTimeInterval(-12)
        self.lastActivityDate = now
        self.displayMode = .notchFlanks(left: .zero, right: CGRect(x: 0, y: 0, width: 500, height: 32))
    }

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
            self.lastActivityDate = restored.lastActivityDate
            self.claudeSessionStarts = restored.claudeSessionStarts
            self.codexSessionStarts = restored.codexSessionStarts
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

    var isTemporarilyHidden: Bool {
        guard let hiddenUntil else { return false }
        return Date() < hiddenUntil
    }

    func hideTemporarily(for seconds: TimeInterval) {
        hiddenUntil = Date().addingTimeInterval(seconds)
    }

    func clearTemporaryHide() {
        hiddenUntil = nil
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

    /// Whether the bar should be visible on an external OLED display right now.
    /// Stays visible while any agent is running/waiting, while any notification is unacked,
    /// while any quota is low (<= 20%), while the popover is open, or within 5m of recent activity.
    func shouldShowBarOnExternalOLED(now: Date = .now) -> Bool {
        if isPopoverVisible { return true }
        if snapshots.contains(where: { $0.runState.isAttentionWorthy }) { return true }
        if snapshots.contains(where: { ($0.fiveHour?.remainingPercent ?? 100) <= 20 }) { return true }
        if let lastActivityDate, now.timeIntervalSince(lastActivityDate) < Self.externalOLEDGraceSeconds {
            return true
        }
        return false
    }

    /// On built-in notch screens, always show all 3 providers.
    /// On external OLED screens, show ALL 3 providers whenever the bar is visible, or none when hidden.
    var visibleBarSnapshots: [ProviderSnapshot] {
        guard isExternalOLED else { return snapshots }
        return shouldShowBarOnExternalOLED() ? snapshots : []
    }

    func start() {
        startHookServer()
        Task { await refreshQuotas() }
        rescheduleQuotaTimer()
    }

    func stop() {
        persistState()
        quotaTimer?.invalidate()
        hookServer?.stop()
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
            switch event.eventName {
            case "UserPromptSubmit":
                codexSessionStarts[event.sessionID] = SessionStartRecord(startedAt: now, ownerBundleID: frontmostBundleID)
                updateRunState(for: .codex, to: .running(startedAt: now, ownerBundleID: frontmostBundleID))
            case "PreToolUse":
                if codexSessionStarts[event.sessionID] == nil {
                    codexSessionStarts[event.sessionID] = SessionStartRecord(startedAt: now, ownerBundleID: frontmostBundleID)
                }
                let info = codexSessionStarts[event.sessionID]
                updateRunState(
                    for: .codex,
                    to: .running(startedAt: info?.startedAt ?? now, ownerBundleID: info?.ownerBundleID ?? frontmostBundleID)
                )
            case "PermissionRequest":
                if codexSessionStarts[event.sessionID] == nil {
                    codexSessionStarts[event.sessionID] = SessionStartRecord(startedAt: now, ownerBundleID: frontmostBundleID)
                }
                let info = codexSessionStarts[event.sessionID]
                updateRunState(
                    for: .codex,
                    to: .waitingApproval(startedAt: info?.startedAt ?? now, ownerBundleID: info?.ownerBundleID ?? frontmostBundleID)
                )
            case "Stop":
                let info = codexSessionStarts.removeValue(forKey: event.sessionID)
                if let earliest = codexSessionStarts.values.min(by: { $0.startedAt < $1.startedAt }) {
                    updateRunState(for: .codex, to: .running(startedAt: earliest.startedAt, ownerBundleID: earliest.ownerBundleID))
                } else {
                    let duration = info.map { now.timeIntervalSince($0.startedAt) } ?? 0
                    if let owner = info?.ownerBundleID, owner == frontmostBundleID {
                        updateRunState(for: .codex, to: .idle)
                    } else {
                        updateRunState(
                            for: .codex,
                            to: .finishedUnread(duration: duration, finishedAt: now, ownerBundleID: info?.ownerBundleID)
                        )
                    }
                }
            case "Interrupt", "SessionEnd":
                codexSessionStarts.removeValue(forKey: event.sessionID)
                if let earliest = codexSessionStarts.values.min(by: { $0.startedAt < $1.startedAt }) {
                    updateRunState(for: .codex, to: .running(startedAt: earliest.startedAt, ownerBundleID: earliest.ownerBundleID))
                } else {
                    updateRunState(for: .codex, to: .idle)
                }
            default:
                break
            }
        }
    }

    private func updateRunState(for provider: AgentProvider, to state: AgentRunState) {
        guard let idx = snapshots.firstIndex(where: { $0.provider == provider }) else { return }
        let previous = snapshots[idx].runState
        snapshots[idx].runState = state
        if state.isAttentionWorthy || previous.isAttentionWorthy {
            lastActivityDate = Date()
        }
        persistState()
    }

    private func persistState() {
        let state = PersistedAppState(
            snapshots: snapshots,
            lastQuotaSync: lastQuotaSync,
            lastActivityDate: lastActivityDate,
            claudeSessionStarts: claudeSessionStarts,
            codexSessionStarts: codexSessionStarts,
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
                let provider = snapshots[idx].provider
                let matchesOwner = (owner == bundleID) || (owner == nil && provider.defaultAppBundleIDs.contains(bundleID))
                if matchesOwner {
                    snapshots[idx].runState = .idle
                    lastActivityDate = Date()
                    changed = true
                }
            }
        }
        if changed { persistState() }
    }

    func activateOrMarkRead(provider: AgentProvider) {
        guard let idx = snapshots.firstIndex(where: { $0.provider == provider }) else { return }
        var candidateBundleIDs: [String] = []
        switch snapshots[idx].runState {
        case .running(_, let owner), .waitingApproval(_, let owner):
            if let owner { candidateBundleIDs.append(owner) }
        case .finishedUnread(_, _, let owner):
            if let owner { candidateBundleIDs.append(owner) }
            snapshots[idx].runState = .idle
            lastActivityDate = Date()
            persistState()
        case .idle:
            break
        }
        candidateBundleIDs.append(contentsOf: provider.defaultAppBundleIDs)

        let running = NSWorkspace.shared.runningApplications
        for bundleID in candidateBundleIDs {
            if let app = running.first(where: { $0.bundleIdentifier == bundleID }) {
                app.activate()
                return
            }
        }

        // If not running yet, launch the primary default app for this provider.
        for bundleID in candidateBundleIDs {
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
    }

    func markAllRead() {
        for idx in snapshots.indices {
            if case .finishedUnread = snapshots[idx].runState {
                snapshots[idx].runState = .idle
            }
        }
        persistState()
    }
}
