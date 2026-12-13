import Foundation
import Network

struct HookEvent: Sendable {
    let provider: AgentProvider
    let eventName: String
    let sessionID: String
    let cwd: String?
}

/// Lightweight loopback HTTP listener (`127.0.0.1:47821`) receiving Claude Code HTTP hooks
/// and Antigravity/Codex command hooks. Properly buffers multi-packet HTTP POST bodies.
final class LocalHookServer: @unchecked Sendable {
    static let defaultPort: UInt16 = 47_821

    private let port: UInt16
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.agentstatusbar.hookserver")
    private let onEvent: @Sendable (HookEvent) -> Void

    init(port: UInt16 = LocalHookServer.defaultPort, onEvent: @escaping @Sendable (HookEvent) -> Void) {
        self.port = port
        self.onEvent = onEvent
    }

    func start() {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection: connection)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("LocalHookServer failed to bind port %d: %@", port, error.localizedDescription)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTP(on: connection, buffer: Data())
    }

    private func receiveHTTP(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var acc = buffer
            if let data { acc.append(data) }

            let headerDelimiter = Data("\r\n\r\n".utf8)
            var ready = isComplete || error != nil
            if let range = acc.range(of: headerDelimiter) {
                let headerStr = String(data: acc[..<range.lowerBound], encoding: .utf8) ?? ""
                let expectedLen = self.parseContentLength(headerStr)
                let bodyLen = acc.count - range.upperBound
                if bodyLen >= expectedLen {
                    ready = true
                }
            }

            if ready {
                if let raw = String(data: acc, encoding: .utf8) {
                    self.parseHTTPRequest(raw)
                }
                let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            } else {
                self.receiveHTTP(on: connection, buffer: acc)
            }
        }
    }

    private func parseContentLength(_ headers: String) -> Int {
        for line in headers.split(separator: "\r\n") {
            if line.lowercased().hasPrefix("content-length:") {
                let val = line.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "0"
                return Int(val) ?? 0
            }
        }
        return 0
    }

    private func parseHTTPRequest(_ raw: String) {
        guard let headerEnd = raw.range(of: "\r\n\r\n") else { return }
        let headerPart = String(raw[..<headerEnd.lowerBound])
        let bodyPart = String(raw[headerEnd.upperBound...])

        let lines = headerPart.split(separator: "\r\n")
        guard let firstLine = lines.first else { return }
        let tokens = firstLine.split(separator: " ")
        guard tokens.count >= 2 else { return }
        let path = String(tokens[1])

        var headerEventName: String?
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("x-hook-event:") {
                headerEventName = line.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces)
            }
        }

        let provider: AgentProvider
        if path.hasPrefix("/hook/claude") {
            provider = .claude
        } else if path.hasPrefix("/hook/codex") {
            provider = .codex
        } else if path.hasPrefix("/hook/antigravity") {
            provider = .gemini
        } else {
            return
        }

        let json = (bodyPart.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]

        let eventName = headerEventName
            ?? (json["hook_event_name"] as? String)
            ?? (json["event"] as? String)
            ?? "unknown"
        let sessionID = (json["session_id"] as? String)
            ?? (json["thread_id"] as? String)
            ?? (json["conversationId"] as? String)
            ?? "default"
        let cwd = (json["cwd"] as? String)
            ?? (json["workspacePath"] as? String)

        onEvent(HookEvent(provider: provider, eventName: eventName, sessionID: sessionID, cwd: cwd))
    }
}
