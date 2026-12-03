import Foundation

struct SpotifyAPIError: LocalizedError {
    let status: Int
    let message: String
    let reason: String?

    var errorDescription: String? {
        switch reason {
        case "PREMIUM_REQUIRED": "Esse comando precisa de Spotify Premium."
        case "NO_ACTIVE_DEVICE": "Nenhum dispositivo ativo. Toque em “Tocar neste Mac”."
        default:
            status == 429 ? "Muitas requisições ao Spotify. Tente em alguns segundos." : message
        }
    }
}

/// Thin client for https://api.spotify.com/v1 with automatic token refresh.
@MainActor
final class SpotifyAPI {
    private let auth: SpotifyAuth
    private let baseURL = URL(string: "https://api.spotify.com/v1")!
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    init(auth: SpotifyAuth) {
        self.auth = auth
    }

    func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T? {
        guard let data = try await send("GET", path, query: query) else { return nil }
        return try decoder.decode(T.self, from: data)
    }

    /// Returns the response body, or `nil` for empty / 204 responses.
    @discardableResult
    func send(
        _ method: String,
        _ path: String,
        query: [String: String] = [:],
        json: [String: Any]? = nil
    ) async throws -> Data? {
        try await perform(method, path, query: query, json: json, allowRetry: true)
    }

    private func perform(
        _ method: String,
        _ path: String,
        query: [String: String],
        json: [String: Any]?,
        allowRetry: Bool
    ) async throws -> Data? {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            // URLComponents leaves "+" alone, which servers read as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }

        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(try await auth.validAccessToken())", forHTTPHeaderField: "Authorization")
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if method != "GET" {
            request.httpBody = Data()
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        if status == 401, allowRetry {
            _ = try await auth.validAccessToken(forceRefresh: true)
            return try await perform(method, path, query: query, json: json, allowRetry: false)
        }
        guard (200..<300).contains(status) else {
            throw parseError(status: status, data: data)
        }
        return (status == 204 || data.isEmpty) ? nil : data
    }

    private func parseError(status: Int, data: Data) -> SpotifyAPIError {
        struct Envelope: Decodable {
            struct Body: Decodable {
                let message: String?
                let reason: String?
            }
            let error: Body
        }
        let body = try? JSONDecoder().decode(Envelope.self, from: data)
        return SpotifyAPIError(
            status: status,
            message: body?.error.message ?? "Erro \(status) na API do Spotify.",
            reason: body?.error.reason
        )
    }
}
