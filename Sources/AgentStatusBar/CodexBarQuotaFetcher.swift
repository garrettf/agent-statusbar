import Foundation

struct ProviderQuotaResult: Sendable {
    let provider: AgentProvider
    let fiveHour: QuotaWindow?
    let weekly: QuotaWindow?
    let updatedAt: Date
}

protocol QuotaFetcher: Sendable {
    func fetchAll() async throws -> [ProviderQuotaResult]
}

/// Shells out to `/opt/homebrew/bin/codexbar usage --json` (standalone; CodexBar.app does not need to be running).
final class CodexBarQuotaFetcher: QuotaFetcher, @unchecked Sendable {
    private let binaryPath: String

    init(binaryPath: String = CodexBarQuotaFetcher.resolveBinaryPath()) {
        self.binaryPath = binaryPath
    }

    static func resolveBinaryPath() -> String {
        let candidates = [
            "/opt/homebrew/bin/codexbar",
            "/usr/local/bin/codexbar",
            "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/opt/homebrew/bin/codexbar"
    }

    func fetchAll() async throws -> [ProviderQuotaResult] {
        let data = try await runCodexBar(arguments: ["usage", "--json"])
        return try Self.parse(data: data)
    }

    func fetchProvider(_ provider: AgentProvider) async throws -> ProviderQuotaResult? {
        let cliProvider: String = switch provider {
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "antigravity"
        }
        let data = try await runCodexBar(arguments: ["usage", "--json", "--provider", cliProvider])
        return try Self.parse(data: data).first { $0.provider == provider }
    }

    private func runCodexBar(arguments: [String]) async throws -> Data {
        let binaryPath = self.binaryPath
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binaryPath)
            process.arguments = arguments

            // Ensure homebrew + user bin paths are available when launched outside a shell.
            var env = ProcessInfo.processInfo.environment
            let extraPaths = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:\(NSHomeDirectory())/.n/bin"
            env["PATH"] = extraPaths + ":" + (env["PATH"] ?? "/usr/bin:/bin")
            process.environment = env

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            process.terminationHandler = { proc in
                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: outData)
                } else {
                    let errStr = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    continuation.resume(throwing: NSError(
                        domain: "CodexBarQuotaFetcher",
                        code: Int(proc.terminationStatus),
                        userInfo: [NSLocalizedDescriptionKey: "codexbar exited \(proc.terminationStatus): \(errStr)"]
                    ))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - JSON Parsing

    private struct Entry: Decodable {
        let provider: String
        let usage: UsagePayload?
    }

    private struct UsagePayload: Decodable {
        let primary: RateWindowPayload?
        let secondary: RateWindowPayload?
        let extraRateWindows: [ExtraRateWindow]?
        let updatedAt: String?
    }

    private struct ExtraRateWindow: Decodable {
        let id: String
        let title: String?
        let window: RateWindowPayload?
    }

    private struct RateWindowPayload: Decodable {
        let usedPercent: Double?
        let resetsAt: String?
        let resetDescription: String?
        let windowMinutes: Int?
    }

    static func parse(data: Data, now: Date = .now) throws -> [ProviderQuotaResult] {
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        var results: [ProviderQuotaResult] = []

        for entry in entries {
            guard let usage = entry.usage else { continue }
            let updatedAt = parseISO8601(usage.updatedAt) ?? now

            switch entry.provider {
            case "codex":
                let fiveH = makeQuotaWindow(from: usage.primary, now: now)
                let weekly = makeQuotaWindow(from: usage.secondary, now: now)
                results.append(ProviderQuotaResult(provider: .codex, fiveHour: fiveH, weekly: weekly, updatedAt: updatedAt))

            case "claude":
                let fiveH = makeQuotaWindow(from: usage.primary, now: now)
                let weekly = makeQuotaWindow(from: usage.secondary, now: now)
                results.append(ProviderQuotaResult(provider: .claude, fiveHour: fiveH, weekly: weekly, updatedAt: updatedAt))

            case "antigravity", "gemini":
                // Antigravity exposes exact Gemini 5h & weekly windows in extraRateWindows.
                let extra5h = usage.extraRateWindows?.first { $0.id == "antigravity-quota-summary-gemini-5h" }?.window
                let extraWk = usage.extraRateWindows?.first { $0.id == "antigravity-quota-summary-gemini-weekly" }?.window
                let fiveH = makeQuotaWindow(from: extra5h ?? usage.primary, now: now)
                let weekly = makeQuotaWindow(from: extraWk ?? usage.secondary, now: now)
                results.append(ProviderQuotaResult(provider: .gemini, fiveHour: fiveH, weekly: weekly, updatedAt: updatedAt))

            default:
                continue
            }
        }
        return results
    }

    private static func makeQuotaWindow(from payload: RateWindowPayload?, now: Date) -> QuotaWindow? {
        guard let payload, let used = payload.usedPercent else { return nil }
        let remaining = max(0, min(100, Int((100.0 - used).rounded())))
        let resetsAt = parseISO8601(payload.resetsAt)
            ?? parseResetDescription(payload.resetDescription, windowMinutes: payload.windowMinutes, now: now)
        return QuotaWindow(remainingPercent: remaining, resetsAt: resetsAt)
    }

    private static func parseISO8601(_ str: String?) -> Date? {
        guard let str else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: str) { return d }
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: str)
    }

    /// Parses Claude's human-readable reset strings such as:
    /// - "Resets 7:50pm (America/Los_Angeles) · 3h 42m of 5h"
    /// - "Resets Dec 17 at 7pm (America/Los_Angeles) · day 2 of 7"
    private static func parseResetDescription(_ desc: String?, windowMinutes: Int?, now: Date) -> Date? {
        guard let desc else { return nil }

        // 1. Check for "· Xh Ym of 5h" -> remaining = 5h - elapsed.
        if let range = desc.range(of: #"(\d+)h\s*(\d+)m\s+of\s+(\d+)h"#, options: .regularExpression) {
            let sub = String(desc[range])
            let nums = sub.split { !$0.isNumber }.compactMap { Int($0) }
            if nums.count == 3 {
                let elapsedMinutes = nums[0] * 60 + nums[1]
                let totalMinutes = nums[2] * 60
                let remaining = max(0, totalMinutes - elapsedMinutes)
                return now.addingTimeInterval(TimeInterval(remaining * 60))
            }
        }

        // 2. Check for "Resets Dec 17 at 7pm"
        if let range = desc.range(of: #"Resets\s+([A-Z][a-z]{2}\s+\d{1,2})\s+at\s+(\d{1,2}(?::\d{2})?[ap]m)"#, options: .regularExpression) {
            let matched = String(desc[range]).replacingOccurrences(of: "Resets ", with: "")
            let calendar = Calendar.current
            let year = calendar.component(.year, from: now)
            for pattern in ["MMM d 'at' h:mma yyyy", "MMM d 'at' ha yyyy"] {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.timeZone = TimeZone.current
                df.dateFormat = pattern
                if let date = df.date(from: "\(matched) \(year)") {
                    if date < now.addingTimeInterval(-3600) {
                        return calendar.date(byAdding: .year, value: 1, to: date)
                    }
                    return date
                }
            }
        }

        // 3. Check for "Resets 7:50pm" (same day or next day)
        if let range = desc.range(of: #"Resets\s+(\d{1,2}(?::\d{2})?[ap]m)"#, options: .regularExpression) {
            let timeStr = String(desc[range]).replacingOccurrences(of: "Resets ", with: "")
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone.current
            for pattern in ["h:mma", "ha"] {
                df.dateFormat = pattern
                if let parsed = df.date(from: timeStr) {
                    let cal = Calendar.current
                    let hm = cal.dateComponents([.hour, .minute], from: parsed)
                    if var candidate = cal.date(bySettingHour: hm.hour ?? 0, minute: hm.minute ?? 0, second: 0, of: now) {
                        if candidate <= now {
                            candidate = cal.date(byAdding: .day, value: 1, to: candidate) ?? candidate
                        }
                        return candidate
                    }
                }
            }
        }

        // 4. Fallback for "day X of 7"
        if let range = desc.range(of: #"day\s+(\d+)\s+of\s+(\d+)"#, options: .regularExpression) {
            let nums = String(desc[range]).split { !$0.isNumber }.compactMap { Int($0) }
            if nums.count == 2 {
                let remainingDays = max(0, nums[1] - nums[0])
                return now.addingTimeInterval(TimeInterval(remainingDays * 86_400))
            }
        }

        return nil
    }
}
