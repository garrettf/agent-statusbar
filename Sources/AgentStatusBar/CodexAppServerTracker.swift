import Foundation
import Network

/// Connects directly to the shared Codex `app-server-daemon` over its Unix domain socket
/// (`~/.codex/app-server-control/app-server-control.sock`) using a lightweight RFC 6455 WebSocket
/// transport over `NWConnection(.unix)` (avoiding `NWProtocolWebSocket`'s missing `Host` header on
/// Unix sockets).
///
/// Combines real-time push notifications with a 2s `thread/loaded/list` + `thread/read` sync so
/// threads started by *other* clients (e.g. Claude's `codex_thread_bridge` subagents) are always
/// visible. Subagent threads (`originator == "codex_thread_bridge"`, `ephemeral == true`, or
/// `parentThreadId != nil`) show live running activity while active, but never trigger an unread
/// notification when they finish.
final class CodexAppServerTracker: @unchecked Sendable {
    private struct TrackedThread {
        var startedAt: Date
        var waitingApproval: Bool
        var isSubagent: Bool
    }

    private let socketPath: String
    private let queue = DispatchQueue(label: "com.agentstatusbar.codex-app-server")
    private var connection: NWConnection?
    private var pollTimer: DispatchSourceTimer?
    private var isStopped = false
    private var handshakeComplete = false
    private var readBuffer = Data()

    private var nextRequestID = 1
    private var pendingMethodByID: [Int: String] = [:]
    private var activeThreads: [String: TrackedThread] = [:]
    private var unreadThreads: Set<String> = []
    private let onStateChange: @Sendable (AgentRunState) -> Void

    init(
        socketPath: String = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".codex/app-server-control/app-server-control.sock").path,
        onStateChange: @escaping @Sendable (AgentRunState) -> Void
    ) {
        self.socketPath = socketPath
        self.onStateChange = onStateChange
    }

    func start() {
        queue.async { [weak self] in
            self?.isStopped = false
            self?.connect()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isStopped = true
            self.pollTimer?.cancel()
            self.pollTimer = nil
            self.connection?.cancel()
            self.connection = nil
        }
    }

    func clearUnread() {
        queue.async { [weak self] in
            guard let self else { return }
            self.unreadThreads.removeAll()
            self.emitAggregateState()
        }
    }

    // MARK: - Raw Unix-Socket RFC 6455 WebSocket

    private func connect() {
        guard !isStopped else { return }
        guard FileManager.default.fileExists(atPath: socketPath) else {
            scheduleReconnect(delay: 5.0)
            return
        }

        handshakeComplete = false
        readBuffer.removeAll(keepingCapacity: true)
        pendingMethodByID.removeAll()

        let conn = NWConnection(to: .unix(path: socketPath), using: .tcp)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendWebSocketUpgrade(on: conn)
                self.readLoop(on: conn)
            case .failed, .cancelled:
                if self.connection === conn {
                    self.connection = nil
                    self.pollTimer?.cancel()
                    self.pollTimer = nil
                    self.scheduleReconnect(delay: 3.0)
                }
            default:
                break
            }
        }

        conn.start(queue: queue)
    }

    private func scheduleReconnect(delay: TimeInterval) {
        guard !isStopped else { return }
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.connect()
        }
    }

    private func sendWebSocketUpgrade(on conn: NWConnection) {
        var keyBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, keyBytes.count, &keyBytes)
        let key = Data(keyBytes).base64EncodedString()
        let req = "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
        conn.send(content: Data(req.utf8), completion: .idempotent)
    }

    private func readLoop(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.readBuffer.append(data)
                self.processBuffer(on: conn)
            }
            if isComplete || error != nil {
                if self.connection === conn {
                    conn.cancel()
                }
                return
            }
            if !self.isStopped, self.connection === conn {
                self.readLoop(on: conn)
            }
        }
    }

    private func processBuffer(on conn: NWConnection) {
        if !handshakeComplete {
            let delimiter = Data("\r\n\r\n".utf8)
            guard let range = readBuffer.range(of: delimiter) else { return }
            let headerData = readBuffer[..<range.upperBound]
            readBuffer.removeSubrange(..<range.upperBound)
            guard let headerStr = String(data: headerData, encoding: .utf8),
                  headerStr.contains("101") else {
                conn.cancel()
                return
            }
            handshakeComplete = true
            sendInitialize()
        }

        // Decode RFC 6455 frames from server (unmasked).
        while readBuffer.count >= 2 {
            let b0 = readBuffer[readBuffer.startIndex]
            let b1 = readBuffer[readBuffer.index(after: readBuffer.startIndex)]
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            var payloadLen = UInt64(b1 & 0x7F)
            var offset = 2

            if payloadLen == 126 {
                guard readBuffer.count >= offset + 2 else { return }
                let hi = UInt64(readBuffer[readBuffer.startIndex + offset])
                let lo = UInt64(readBuffer[readBuffer.startIndex + offset + 1])
                payloadLen = (hi << 8) | lo
                offset += 2
            } else if payloadLen == 127 {
                guard readBuffer.count >= offset + 8 else { return }
                var val: UInt64 = 0
                for i in 0..<8 {
                    val = (val << 8) | UInt64(readBuffer[readBuffer.startIndex + offset + i])
                }
                payloadLen = val
                offset += 8
            }

            let maskLen = masked ? 4 : 0
            let totalLen = offset + maskLen + Int(payloadLen)
            guard readBuffer.count >= totalLen else { return }

            let payloadStart = readBuffer.startIndex + offset + maskLen
            var payload = Data(readBuffer[payloadStart..<(readBuffer.startIndex + totalLen)])
            if masked {
                let maskStart = readBuffer.startIndex + offset
                for i in 0..<payload.count {
                    payload[i] ^= readBuffer[maskStart + (i % 4)]
                }
            }
            readBuffer.removeFirst(totalLen)

            switch opcode {
            case 0x1: // Text frame
                handleMessageData(payload)
            case 0x9: // Ping -> reply Pong
                sendWebSocketFrame(opcode: 0xA, payload: payload)
            case 0x8: // Close
                conn.cancel()
                return
            default:
                break
            }
        }
    }

    private func sendWebSocketFrame(opcode: UInt8, payload: Data) {
        guard let connection, handshakeComplete else { return }
        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F))

        let len = payload.count
        if len < 126 {
            frame.append(0x80 | UInt8(len))
        } else if len < 65_536 {
            frame.append(0x80 | 126)
            frame.append(UInt8((len >> 8) & 0xFF))
            frame.append(UInt8(len & 0xFF))
        } else {
            frame.append(0x80 | 127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(len) >> shift) & 0xFF))
            }
        }

        var mask = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, 4, &mask)
        frame.append(contentsOf: mask)

        var maskedPayload = Data(count: len)
        payload.withUnsafeBytes { src in
            maskedPayload.withUnsafeMutableBytes { dst in
                for i in 0..<len {
                    dst[i] = src[i] ^ mask[i % 4]
                }
            }
        }
        frame.append(maskedPayload)
        connection.send(content: frame, completion: .idempotent)
    }

    private func sendRequest(method: String, params: [String: Any]) {
        let reqID = nextRequestID
        nextRequestID += 1
        pendingMethodByID[reqID] = method
        sendJSON(["id": reqID, "method": method, "params": params])
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        sendWebSocketFrame(opcode: 0x1, payload: data)
    }

    // MARK: - Protocol Handshake & Polling

    private func sendInitialize() {
        sendRequest(method: "initialize", params: [
            "clientInfo": ["name": "agent-statusbar", "version": "0.1.0"],
            "capabilities": ["experimentalApi": true]
        ])
    }

    private func startLoadedPolling() {
        pollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 2.0)
        timer.setEventHandler { [weak self] in
            self?.sendRequest(method: "thread/loaded/list", params: [:])
        }
        timer.resume()
        pollTimer = timer
    }

    // MARK: - Protocol Handling

    private func handleMessageData(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if let id = json["id"] as? Int, let result = json["result"] as? [String: Any] {
            let method = pendingMethodByID.removeValue(forKey: id)
            switch method {
            case "initialize":
                sendJSON(["method": "initialized", "params": [:]])
                startLoadedPolling()
            case "thread/loaded/list":
                handleLoadedList(result)
            case "thread/read":
                handleThreadRead(result)
            default:
                break
            }
            return
        }

        guard let method = json["method"] as? String else { return }
        let params = json["params"] as? [String: Any] ?? [:]

        switch method {
        case "turn/started":
            let threadID = (params["threadId"] as? String) ?? "default"
            if activeThreads[threadID] == nil {
                activeThreads[threadID] = TrackedThread(startedAt: Date(), waitingApproval: false, isSubagent: false)
            }
            unreadThreads.remove(threadID)
            emitAggregateState()

        case "turn/completed":
            let threadID = (params["threadId"] as? String) ?? "default"
            if let prev = activeThreads.removeValue(forKey: threadID) {
                if !prev.isSubagent {
                    unreadThreads.insert(threadID)
                    emitAggregateState(justFinishedDuration: Date().timeIntervalSince(prev.startedAt))
                } else {
                    emitAggregateState()
                }
            }

        case "thread/status/changed":
            let threadID = (params["threadId"] as? String) ?? "default"
            let status = params["status"] as? [String: Any]
            let isSubagent = activeThreads[threadID]?.isSubagent ?? false
            applyThreadStatus(threadID: threadID, status: status, isSubagent: isSubagent)

        case "thread/readState/changed":
            let threadID = (params["threadId"] as? String) ?? "default"
            let isUnread = (params["isUnread"] as? Bool)
                ?? ((params["readState"] as? String)?.lowercased() == "unread")
            if isUnread {
                unreadThreads.insert(threadID)
            } else {
                unreadThreads.remove(threadID)
            }
            emitAggregateState()

        default:
            break
        }
    }

    private func handleLoadedList(_ result: [String: Any]) {
        let loadedIDs = Set((result["data"] as? [String]) ?? [])

        // Any previously active thread that is no longer loaded has finished.
        var finishedDuration: TimeInterval = 0
        let disappeared = Set(activeThreads.keys).subtracting(loadedIDs)
        for id in disappeared {
            if let prev = activeThreads.removeValue(forKey: id) {
                if !prev.isSubagent {
                    unreadThreads.insert(id)
                    finishedDuration = max(finishedDuration, Date().timeIntervalSince(prev.startedAt))
                }
            }
        }
        if !disappeared.isEmpty {
            emitAggregateState(justFinishedDuration: finishedDuration)
        }

        // Read each currently loaded thread to inspect live status + subagent originator.
        for id in loadedIDs {
            sendRequest(method: "thread/read", params: ["threadId": id])
        }
    }

    private func handleThreadRead(_ result: [String: Any]) {
        let thread = (result["thread"] as? [String: Any]) ?? result
        guard let id = thread["id"] as? String else { return }

        let originator = (thread["originator"] as? String) ?? ""
        let ephemeral = (thread["ephemeral"] as? Bool) ?? false
        let hasParent = (thread["parentThreadId"] as? String) != nil
        let isSubagent = ephemeral
            || hasParent
            || originator.localizedCaseInsensitiveContains("bridge")
            || originator.localizedCaseInsensitiveContains("subagent")
            || originator.localizedCaseInsensitiveContains("mcp")

        let status = thread["status"] as? [String: Any]
        applyThreadStatus(threadID: id, status: status, isSubagent: isSubagent)
    }

    private func applyThreadStatus(threadID: String, status: [String: Any]?, isSubagent: Bool) {
        let type = (status?["type"] as? String) ?? ""
        let flags = (status?["activeFlags"] as? [String]) ?? []
        let waiting = flags.contains { $0.localizedCaseInsensitiveContains("approval") || $0.localizedCaseInsensitiveContains("input") }

        switch type {
        case "active", "running", "inProgress":
            let existingStart = activeThreads[threadID]?.startedAt ?? Date()
            activeThreads[threadID] = TrackedThread(startedAt: existingStart, waitingApproval: waiting, isSubagent: isSubagent)
            unreadThreads.remove(threadID)
            emitAggregateState()

        case "idle", "notLoaded", "systemError":
            if let prev = activeThreads.removeValue(forKey: threadID) {
                let subagent = prev.isSubagent || isSubagent
                if !subagent {
                    unreadThreads.insert(threadID)
                    emitAggregateState(justFinishedDuration: Date().timeIntervalSince(prev.startedAt))
                } else {
                    // Subagent finished: clear running state, do NOT produce an unread notification.
                    emitAggregateState()
                }
            }

        default:
            break
        }
    }

    private func emitAggregateState(justFinishedDuration: TimeInterval = 0) {
        if let waiting = activeThreads.values.first(where: { $0.waitingApproval }) {
            onStateChange(.waitingApproval(startedAt: waiting.startedAt, ownerBundleID: nil))
        } else if let earliest = activeThreads.values.min(by: { $0.startedAt < $1.startedAt }) {
            onStateChange(.running(startedAt: earliest.startedAt, ownerBundleID: nil))
        } else if !unreadThreads.isEmpty {
            onStateChange(.finishedUnread(duration: justFinishedDuration, finishedAt: Date(), ownerBundleID: nil))
        } else {
            onStateChange(.idle)
        }
    }
}
