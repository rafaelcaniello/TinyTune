import AppKit
import Foundation
import Observation

struct TokenSet: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    /// Space-separated scopes granted (nil for tokens saved by older versions).
    var scope: String?
}

enum AuthError: LocalizedError {
    case missingClientID
    case stateMismatch
    case denied(String)
    case noCode
    case notLoggedIn
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingClientID: "Informe o Client ID do seu app no Spotify."
        case .stateMismatch: "Resposta de login inválida (state não confere)."
        case .denied(let reason): "Login recusado: \(reason)"
        case .noCode: "O Spotify não retornou o código de autorização."
        case .notLoggedIn: "Você não está conectado ao Spotify."
        case .http(let status, let body): "Erro \(status) no login: \(body)"
        }
    }
}

/// Spotify OAuth (Authorization Code + PKCE) with a loopback redirect.
@MainActor
@Observable
final class SpotifyAuth {
    static let redirectPort: UInt16 = 8765
    static var redirectURI: String { "http://127.0.0.1:\(redirectPort)/callback" }
    static let scopes = [
        "user-read-playback-state",
        "user-modify-playback-state",
        "user-read-currently-playing",
        "streaming",
        "user-read-private",
        "playlist-read-private",
        "playlist-read-collaborative",
        "user-library-read",
        "user-library-modify",
        "user-read-recently-played",
    ]

    private static let clientIDKey = "spotifyClientID"
    private static let tokenAccount = "spotify-tokens"

    var clientID: String {
        didSet { UserDefaults.standard.set(clientID, forKey: Self.clientIDKey) }
    }

    private(set) var tokens: TokenSet?
    private(set) var isLoggingIn = false
    var isLoggedIn: Bool { tokens != nil }

    /// True when the saved login is missing a scope this version needs
    /// (e.g. after an update added one). Fixed by signing in again.
    var needsReconnect: Bool {
        guard let tokens else { return false }
        let granted = Set((tokens.scope ?? "").split(separator: " ").map(String.init))
        return !Set(Self.scopes.filter { $0 != "streaming" }).isSubset(of: granted)
    }

    @ObservationIgnored private var refreshTask: Task<TokenSet, Error>?
    @ObservationIgnored private var activeServer: LoopbackServer?

    init() {
        clientID = UserDefaults.standard.string(forKey: Self.clientIDKey) ?? ""
        tokens = Keychain.load(TokenSet.self, account: Self.tokenAccount)
    }

    func login() async throws {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw AuthError.missingClientID }

        activeServer?.stop()
        isLoggingIn = true
        defer { isLoggingIn = false }

        let verifier = PKCE.makeVerifier()
        let state = PKCE.randomState()

        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: id),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
        ]

        let server = LoopbackServer(port: Self.redirectPort)
        activeServer = server
        try server.start()
        NSWorkspace.shared.open(components.url!)

        let params = try await server.waitForCallback(timeout: 300)
        activeServer = nil

        if let error = params["error"] { throw AuthError.denied(error) }
        guard params["state"] == state else { throw AuthError.stateMismatch }
        guard let code = params["code"] else { throw AuthError.noCode }

        let newTokens = try await requestToken([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Self.redirectURI,
            "client_id": id,
            "code_verifier": verifier,
        ], previousRefreshToken: nil)
        store(newTokens)
    }

    func cancelLogin() {
        activeServer?.stop()
        activeServer = nil
    }

    func logout() {
        refreshTask?.cancel()
        refreshTask = nil
        tokens = nil
        Keychain.delete(account: Self.tokenAccount)
    }

    /// Returns a non-expired access token, refreshing it when needed.
    func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        guard let current = tokens else { throw AuthError.notLoggedIn }
        if !forceRefresh, current.expiresAt.timeIntervalSinceNow > 60 {
            return current.accessToken
        }
        if let refreshTask {
            return try await refreshTask.value.accessToken
        }

        let clientID = clientID
        let task = Task { [weak self] () throws -> TokenSet in
            guard let self else { throw AuthError.notLoggedIn }
            return try await self.requestToken([
                "grant_type": "refresh_token",
                "refresh_token": current.refreshToken,
                "client_id": clientID,
            ], previousRefreshToken: current.refreshToken, previousScope: current.scope)
        }
        refreshTask = task
        defer { refreshTask = nil }

        do {
            let refreshed = try await task.value
            store(refreshed)
            return refreshed.accessToken
        } catch AuthError.http(let status, let body) where status == 400 {
            // Refresh token revoked or invalid: require a new login.
            logout()
            throw AuthError.http(status, body)
        }
    }

    // MARK: - Private

    private func store(_ newTokens: TokenSet) {
        tokens = newTokens
        Keychain.save(newTokens, account: Self.tokenAccount)
    }

    private func requestToken(
        _ form: [String: String],
        previousRefreshToken: String?,
        previousScope: String? = nil
    ) async throws -> TokenSet {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.formEncoded.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw AuthError.http(status, String(decoding: data, as: UTF8.self))
        }

        struct TokenResponse: Decodable {
            let access_token: String
            let expires_in: Int
            let refresh_token: String?
            let scope: String?
        }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard let refresh = decoded.refresh_token ?? previousRefreshToken else {
            throw AuthError.noCode
        }
        return TokenSet(
            accessToken: decoded.access_token,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(TimeInterval(decoded.expires_in)),
            scope: decoded.scope ?? previousScope
        )
    }
}
