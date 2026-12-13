import Foundation
import Network

/// Connects directly to the shared Codex `app-server-daemon` over its Unix domain WebSocket
/// (`~/.codex/app-server-control/app-server-control.sock`) and streams real-time thread/turn
/// lifecycle events (`thread/status/changed`, `turn/started`, `turn/completed`, `thread/readState/changed`).
final class CodexAppServerTracker: @unchecked Sendable {
    private let socketPath: String
    private let queue = DispatchQueue(label: "com.agentstatusbar.codex-app-server")
    private var connection: NWConnection?
    private var isStopped = false
    private var activeThreads: [String: (startedAt: Date, waitingApproval: Bool)] = [:]
    private var unreadThreads: Set<String> = []
    private var nextRequestID = 1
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

    // MARK: - Connection & WebSocket

    private func connect() {
        guard !isStopped else { return }
        guard FileManager.default.fileExists(atPath: socketPath) else {
            scheduleReconnect(delay: 5.0)
            return
        }

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 16 * 1024 * 1024

        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        let conn = NWConnection(to: .unix(path: socketPath), using: params)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendInitialize()
                self.receiveLoop(on: conn)
            case .failed, .cancelled:
                if self.connection === conn {
                    self.connection = nil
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

    private func sendJSON(_ object: [String: Any]) {
        guard let connection,
              let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "ws-text", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func sendInitialize() {
        let reqID = nextRequestID
        nextRequestID += 1
        sendJSON([
            "id": reqID,
            "method": "initialize",
            "params": [
                "clientInfo": ["name": "agent-statusbar", "version": "0.1.0"],
                "capabilities": ["experimentalApi": true]
            ]
        ])
    }

    private func sendInitializedAndHydrate() {
        sendJSON(["method": "initialized", "params": [:]])
        let listID = nextRequestID
        nextRequestID += 1
        sendJSON([
            "id": listID,
            "method": "thread/list",
            "params": ["limit": 20]
        ])
    }

    private func receiveLoop(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.handleMessageData(data)
            }
            if error == nil, !self.isStopped, self.connection === conn {
                self.receiveLoop(on: conn)
            }
        }
    }

    // MARK: - Protocol Handling

    private func handleMessageData(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        // Handle responses to our requests
        if let id = json["id"] as? Int, let result = json["result"] as? [String: Any] {
            if id == 1 {
                sendInitializedAndHydrate()
                return
            }
            if let threads = result["data"] as? [[String: Any]] {
                hydrate(threads: threads)
            }
            return
        }

        // Handle push notifications
        guard let method = json["method"] as? String else { return }
        let params = json["params"] as? [String: Any] ?? [:]

        switch method {
        case "turn/started":
            let threadID = (params["threadId"] as? String) ?? "default"
            if activeThreads[threadID] == nil {
                activeThreads[threadID] = (startedAt: Date(), waitingApproval: false)
            }
            unreadThreads.remove(threadID)
            emitAggregateState()

        case "turn/completed":
            let threadID = (params["threadId"] as? String) ?? "default"
            let startedAt = activeThreads.removeValue(forKey: threadID)?.startedAt
            unreadThreads.insert(threadID)
            let duration = startedAt.map { Date().timeIntervalSince($0) } ?? 0
            emitAggregateState(justFinishedDuration: duration)

        case "thread/status/changed":
            let threadID = (params["threadId"] as? String) ?? "default"
            let status = params["status"] as? [String: Any]
            applyThreadStatus(threadID: threadID, status: status, isHydration: false)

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

    private func hydrate(threads: [[String: Any]]) {
        for thread in threads {
            guard let id = thread["id"] as? String else { continue }
            if let status = thread["status"] as? [String: Any] {
                applyThreadStatus(threadID: id, status: status, isHydration: true)
            }
        }
        emitAggregateState()
    }

    private func applyThreadStatus(threadID: String, status: [String: Any]?, isHydration: Bool) {
        let type = (status?["type"] as? String) ?? ""
        let flags = (status?["activeFlags"] as? [String]) ?? []
        let waiting = flags.contains { $0.localizedCaseInsensitiveContains("approval") || $0.localizedCaseInsensitiveContains("input") }

        switch type {
        case "active", "running", "inProgress":
            let existingStart = activeThreads[threadID]?.startedAt ?? Date()
            activeThreads[threadID] = (startedAt: existingStart, waitingApproval: waiting)
            unreadThreads.remove(threadID)
            if !isHydration { emitAggregateState() }

        case "idle", "notLoaded", "systemError":
            let wasActive = activeThreads.removeValue(forKey: threadID)
            if let wasActive, !isHydration {
                unreadThreads.insert(threadID)
                emitAggregateState(justFinishedDuration: Date().timeIntervalSince(wasActive.startedAt))
            } else if !isHydration {
                emitAggregateState()
            }

        default:
            break
        }
    }

    private func emitAggregateState(justFinishedDuration: TimeInterval = 0) {
        // Priority: waitingApproval > running > finishedUnread > idle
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
