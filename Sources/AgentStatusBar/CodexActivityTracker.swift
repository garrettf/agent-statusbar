import Foundation

/// Lightweight watcher for local Codex CLI/Desktop activity via `~/.codex/sessions` file modifications.
/// Marks Codex as running while a rollout JSONL file is actively being written to, and flips to
/// `finishedUnread` once writes settle after an active burst.
@MainActor
final class CodexActivityTracker {
    private var timer: Timer?
    private var lastObservedModDate: Date?
    private var activeStartDate: Date?
    private var activeFilePath: String?
    private let sessionsURL: URL
    private let onStateChange: (AgentRunState) -> Void

    init(
        sessionsURL: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/sessions"),
        onStateChange: @escaping (AgentRunState) -> Void
    ) {
        self.sessionsURL = sessionsURL
        self.onStateChange = onStateChange
    }

    func start() {
        // Seed baseline so pre-existing old sessions don't trigger false positives on launch.
        if let latest = latestSessionFile() {
            lastObservedModDate = latest.modDate
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.poll()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        guard let latest = latestSessionFile() else { return }
        let now = Date()
        let age = now.timeIntervalSince(latest.modDate)

        if let prev = lastObservedModDate, latest.modDate > prev {
            lastObservedModDate = latest.modDate
            if activeStartDate == nil || activeFilePath != latest.path {
                activeStartDate = now
                activeFilePath = latest.path
            }
            onStateChange(.running(startedAt: activeStartDate ?? now, ownerBundleID: nil))
            return
        }

        // If we were actively running and no new writes arrived for 8 seconds, treat turn as finished.
        if let startedAt = activeStartDate, age >= 8.0 {
            let duration = max(1, now.timeIntervalSince(startedAt) - 8.0)
            activeStartDate = nil
            onStateChange(.finishedUnread(duration: duration, finishedAt: now, ownerBundleID: nil))
        }
    }

    private func latestSessionFile() -> (path: String, modDate: Date)? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sessionsURL.path) else { return nil }

        // Codex organizes sessions by YYYY/MM/DD/*.jsonl; walk only the most recent year/month/day dirs.
        guard let newestYear = newestSubdirectory(in: sessionsURL),
              let newestMonth = newestSubdirectory(in: newestYear),
              let newestDay = newestSubdirectory(in: newestMonth),
              let files = try? fm.contentsOfDirectory(
                  at: newestDay,
                  includingPropertiesForKeys: [.contentModificationDateKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return nil
        }

        var best: (String, Date)?
        for file in files where file.pathExtension == "jsonl" {
            if let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                if best == nil || mod > best!.1 {
                    best = (file.path, mod)
                }
            }
        }
        return best
    }

    private func newestSubdirectory(in dir: URL) -> URL? {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        return contents
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .first
    }
}
