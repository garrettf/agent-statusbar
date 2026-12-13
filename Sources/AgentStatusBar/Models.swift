import Foundation

enum AgentProvider: String, CaseIterable, Identifiable, Sendable, Codable {
    case claude
    case codex
    case gemini

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .claude: "CLD"
        case .codex: "CDX"
        case .gemini: "GEM"
        }
    }

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        }
    }

    /// Preferred app bundle IDs to focus when clicking this provider row (when no specific
    /// terminal/owner bundle ID was recorded for the session).
    var defaultAppBundleIDs: [String] {
        switch self {
        case .claude: ["com.anthropic.claudefordesktop", "com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal"]
        case .codex:  ["com.openai.codex", "com.openai.chat", "com.mitchellh.ghostty"]
        case .gemini: ["com.google.GeminiMacOS"]
        }
    }
}

struct QuotaWindow: Sendable, Equatable, Codable {
    /// Remaining percentage in 0...100.
    let remainingPercent: Int
    /// Next reset timestamp, if known.
    let resetsAt: Date?

    func formattedReset(from now: Date = .now) -> String? {
        guard let resetsAt else { return nil }
        let seconds = max(0, Int(resetsAt.timeIntervalSince(now)))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 {
            return "\(days)d\(hours)h"
        } else if hours > 0 {
            return "\(hours)h\(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }
}

enum AgentRunState: Sendable, Equatable, Codable {
    case idle
    case running(startedAt: Date, ownerBundleID: String?)
    case waitingApproval(startedAt: Date, ownerBundleID: String?)
    case finishedUnread(duration: TimeInterval, finishedAt: Date, ownerBundleID: String?)

    var isAttentionWorthy: Bool {
        switch self {
        case .idle: false
        case .running, .waitingApproval, .finishedUnread: true
        }
    }
}

struct ProviderSnapshot: Identifiable, Sendable, Equatable, Codable {
    let provider: AgentProvider
    var fiveHour: QuotaWindow?
    var weekly: QuotaWindow?
    var runState: AgentRunState
    var lastUpdated: Date

    var id: AgentProvider { provider }
}

enum DisplayMode: Sendable, Equatable {
    case notchFlanks(left: CGRect, right: CGRect)
    case externalOLED(screenFrame: CGRect)
}
