import Foundation

struct SessionStartRecord: Codable, Sendable {
    let startedAt: Date
    let ownerBundleID: String?
}

struct PersistedAppState: Codable, Sendable {
    var snapshots: [ProviderSnapshot]
    var lastQuotaSync: Date?
    var lastActivityDate: Date?
    var claudeSessionStarts: [String: SessionStartRecord]
    var codexSessionStarts: [String: SessionStartRecord]
    var antigravitySessionStarts: [String: SessionStartRecord]

    init(
        snapshots: [ProviderSnapshot],
        lastQuotaSync: Date?,
        lastActivityDate: Date?,
        claudeSessionStarts: [String: SessionStartRecord],
        codexSessionStarts: [String: SessionStartRecord] = [:],
        antigravitySessionStarts: [String: SessionStartRecord]
    ) {
        self.snapshots = snapshots
        self.lastQuotaSync = lastQuotaSync
        self.lastActivityDate = lastActivityDate
        self.claudeSessionStarts = claudeSessionStarts
        self.codexSessionStarts = codexSessionStarts
        self.antigravitySessionStarts = antigravitySessionStarts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snapshots = try c.decode([ProviderSnapshot].self, forKey: .snapshots)
        lastQuotaSync = try c.decodeIfPresent(Date.self, forKey: .lastQuotaSync)
        lastActivityDate = try c.decodeIfPresent(Date.self, forKey: .lastActivityDate)
        claudeSessionStarts = try c.decodeIfPresent([String: SessionStartRecord].self, forKey: .claudeSessionStarts) ?? [:]
        codexSessionStarts = try c.decodeIfPresent([String: SessionStartRecord].self, forKey: .codexSessionStarts) ?? [:]
        antigravitySessionStarts = try c.decodeIfPresent([String: SessionStartRecord].self, forKey: .antigravitySessionStarts) ?? [:]
    }
}

enum StatePersistence {
    private static let refreshIntervalKey = "quotaRefreshIntervalSeconds"
    static let refreshIntervalPresets: [TimeInterval] = [30, 60, 90, 120, 300]

    static var stateFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("agent-statusbar", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    static func loadRefreshInterval() -> TimeInterval {
        // 1. CLI flag override: `--refresh-interval <seconds>`
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--refresh-interval"),
           idx + 1 < args.count,
           let seconds = Double(args[idx + 1]),
           seconds >= 10 {
            return seconds
        }
        // 2. Environment variable override
        if let envVal = ProcessInfo.processInfo.environment["AGENT_STATUSBAR_REFRESH_INTERVAL"],
           let seconds = Double(envVal),
           seconds >= 10 {
            return seconds
        }
        // 3. Persisted UserDefaults
        let saved = UserDefaults.standard.double(forKey: refreshIntervalKey)
        return saved >= 10 ? saved : 90
    }

    static func saveRefreshInterval(_ seconds: TimeInterval) {
        UserDefaults.standard.set(max(10, seconds), forKey: refreshIntervalKey)
    }

    static func loadState(now: Date = .now) -> PersistedAppState? {
        guard let data = try? Data(contentsOf: stateFileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var state = try? decoder.decode(PersistedAppState.self, from: data) else { return nil }

        // Prune stale running/waitingApproval states older than 4 hours (e.g., agent crashed without Stop).
        let staleCutoff = now.addingTimeInterval(-4 * 3600)
        state.claudeSessionStarts = state.claudeSessionStarts.filter { $0.value.startedAt > staleCutoff }
        state.codexSessionStarts = state.codexSessionStarts.filter { $0.value.startedAt > staleCutoff }
        state.antigravitySessionStarts = state.antigravitySessionStarts.filter { $0.value.startedAt > staleCutoff }
        for idx in state.snapshots.indices {
            switch state.snapshots[idx].runState {
            case .running(let startedAt, _), .waitingApproval(let startedAt, _):
                if startedAt <= staleCutoff {
                    state.snapshots[idx].runState = .idle
                }
            case .idle, .finishedUnread:
                break
            }
        }
        return state
    }

    static func saveState(_ state: PersistedAppState) {
        let url = stateFileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
