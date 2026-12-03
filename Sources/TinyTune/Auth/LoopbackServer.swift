import Foundation
import Network

enum LoopbackError: LocalizedError {
    case timeout
    case invalidPort

    var errorDescription: String? {
        switch self {
        case .timeout: "O login demorou demais e foi cancelado."
        case .invalidPort: "Porta de redirecionamento inválida."
        }
    }
}

/// Tiny HTTP server bound to the loopback interface that waits for a single
/// OAuth redirect (`GET /callback?...`) and returns its query parameters.
final class LoopbackServer: @unchecked Sendable {
    private let port: UInt16
    private let queue = DispatchQueue(label: "TinyTune.oauth-loopback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var pendingResult: Result<[String: String], Error>?
    private var finished = false

    init(port: UInt16) {
        self.port = port
    }

    func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw LoopbackError.invalidPort }
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params, on: nwPort)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                self?.finish(.failure(error))
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func waitForCallback(timeout: TimeInterval) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                if let result = self.pendingResult {
                    cont.resume(with: result)
                    return
                }
                self.continuation = cont
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    self.finish(.failure(LoopbackError.timeout))
                }
            }
        }
    }

    func stop() {
        queue.async { self.finish(.failure(CancellationError())) }
    }

    // MARK: - Private (always on `queue`)

    private func finish(_ result: Result<[String: String], Error>) {
        guard !finished else { return }
        finished = true
        listener?.cancel()
        listener = nil
        if let continuation {
            continuation.resume(with: result)
            self.continuation = nil
        } else {
            pendingResult = result
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let requestLine = request.components(separatedBy: "\r\n").first ?? ""
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2,
                  let components = URLComponents(string: String(parts[1])),
                  components.path == "/callback"
            else {
                self.respond(connection, status: "404 Not Found", body: "")
                return
            }

            var params: [String: String] = [:]
            for item in components.queryItems ?? [] {
                params[item.name] = item.value ?? ""
            }

            let success = params["code"] != nil
            self.respond(connection, status: "200 OK", body: Self.page(success: success))
            self.finish(.success(params))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let response = """
        HTTP/1.1 \(status)\r
        Content-Type: text/html; charset=utf-8\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        \r
        \(body)
        """
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func page(success: Bool) -> String {
        let title = success ? "Pronto! 🎧" : "Login não concluído"
        let message = success
            ? "O TinyTune já está conectado. Pode fechar esta aba."
            : "Volte ao TinyTune na barra de menu e tente de novo."
        return """
        <!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>TinyTune</title>
        <style>body{font-family:-apple-system,system-ui;background:#111;color:#eee;display:grid;place-items:center;height:100vh;margin:0}
        div{text-align:center}h1{font-size:28px;margin:0 0 8px}p{color:#aaa}</style></head>
        <body><div><h1>\(title)</h1><p>\(message)</p></div></body></html>
        """
    }
}
