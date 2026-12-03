import Foundation
import Observation

/// App state: playback, devices, search and the commands sent to Spotify.
@MainActor
@Observable
final class PlayerStore {
    static let shared = PlayerStore()

    enum Route { case main, settings }

    let auth: SpotifyAuth
    let librespot: LibrespotManager
    @ObservationIgnored let api: SpotifyAPI

    var route: Route = .main
    private(set) var playback: PlaybackState?
    private(set) var playbackFetchedAt = Date()
    private(set) var devices: [Device] = []
    private(set) var myPlaylists: [Playlist] = []

    var searchText = ""
    private(set) var trackResults: [Track] = []
    private(set) var playlistResults: [Playlist] = []
    private(set) var isSearching = false

    var errorMessage: String?

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var didAutoTransfer = false
    @ObservationIgnored private var tick = 0

    init() {
        let auth = SpotifyAuth()
        self.auth = auth
        self.api = SpotifyAPI(auth: auth)
        self.librespot = LibrespotManager()
    }

    // MARK: - Derived state

    var macDevice: Device? { devices.first { $0.name == LibrespotManager.deviceName } }
    var isPlaying: Bool { playback?.isPlaying ?? false }
    var isPlayingHere: Bool { playback?.device?.name == LibrespotManager.deviceName }
    var currentItem: Track? { playback?.item }
    var shuffleOn: Bool { playback?.shuffleState ?? false }
    var repeatMode: RepeatMode { RepeatMode(rawValue: playback?.repeatState ?? "off") ?? .off }
    var duration: Int { currentItem?.durationMs ?? 0 }
    var volume: Int? { playback?.device?.volumePercent }

    var menuBarTitle: String? {
        guard isPlaying, let name = currentItem?.name else { return nil }
        return name.count > 24 ? String(name.prefix(23)) + "…" : name
    }

    /// Progress interpolated locally between polls.
    func progress(at date: Date) -> Int {
        guard let base = playback?.progressMs else { return 0 }
        let elapsed = isPlaying ? Int(date.timeIntervalSince(playbackFetchedAt) * 1000) : 0
        return min(base + elapsed, max(duration, 0))
    }

    // MARK: - Session

    func bootstrap() {
        if auth.isLoggedIn { startSession() }
    }

    func login() {
        errorMessage = nil
        Task {
            do {
                try await auth.login()
                startSession()
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func logout() {
        pollTask?.cancel()
        pollTask = nil
        librespot.forgetCredentials()
        auth.logout()
        playback = nil
        devices = []
        myPlaylists = []
        trackResults = []
        playlistResults = []
        searchText = ""
        didAutoTransfer = false
        route = .main
    }

    private func startSession() {
        startPlayer()
        startPolling()
        Task { await loadMyPlaylists() }
    }

    /// Starts (or restarts) the local player. Without cached credentials,
    /// librespot opens its own Spotify sign-in page in the browser.
    func startPlayer() {
        librespot.restart()
    }

    /// Discards the player's credentials and signs it in again.
    func reloginPlayer() {
        librespot.forgetCredentials()
        librespot.restart()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let delay: Duration = self.isPlaying || self.macDevice == nil ? .seconds(3) : .seconds(6)
                try? await Task.sleep(for: delay)
            }
        }
    }

    func refresh() async {
        guard auth.isLoggedIn else { return }
        do {
            let state: PlaybackState? = try await api.get("me/player", query: ["additional_types": "track,episode"])
            playback = state
            playbackFetchedAt = Date()

            // Devices change rarely; poll them less often once ours is known.
            if macDevice == nil || tick % 5 == 0 {
                let response: DevicesResponse? = try await api.get("me/player/devices")
                devices = response?.devices ?? []
            }
            tick += 1

            if macDevice != nil { librespot.markRunning() }
            await autoTransferIfIdle()
        } catch {
            if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
        }
    }

    /// When nothing is active, make the Mac the active device so controls work.
    private func autoTransferIfIdle() async {
        guard !didAutoTransfer, playback == nil, let id = macDevice?.id else { return }
        didAutoTransfer = true
        _ = try? await api.send("PUT", "me/player", json: ["device_ids": [id], "play": false])
    }

    // MARK: - Playback commands

    func togglePlay() {
        let wasPlaying = isPlaying
        playback?.isPlaying.toggle()
        perform {
            if wasPlaying {
                try await self.api.send("PUT", "me/player/pause")
            } else {
                try await self.startPlayback(body: nil)
            }
        }
    }

    func next() { perform { try await self.api.send("POST", "me/player/next") } }

    func previous() { perform { try await self.api.send("POST", "me/player/previous") } }

    func toggleShuffle() {
        let newValue = !shuffleOn
        playback?.shuffleState = newValue
        perform { try await self.api.send("PUT", "me/player/shuffle", query: ["state": newValue ? "true" : "false"]) }
    }

    func cycleRepeat() {
        let mode = repeatMode.next
        playback?.repeatState = mode.rawValue
        perform { try await self.api.send("PUT", "me/player/repeat", query: ["state": mode.rawValue]) }
    }

    func setVolume(_ percent: Int) {
        let value = max(0, min(100, percent))
        playback?.device?.volumePercent = value
        perform { try await self.api.send("PUT", "me/player/volume", query: ["volume_percent": String(value)]) }
    }

    func seek(to ms: Int) {
        playback?.progressMs = ms
        playbackFetchedAt = Date()
        perform { try await self.api.send("PUT", "me/player/seek", query: ["position_ms": String(ms)]) }
    }

    func transferHere() {
        guard let id = macDevice?.id else {
            errorMessage = "O player do TinyTune ainda não apareceu no Spotify."
            return
        }
        perform { try await self.api.send("PUT", "me/player", json: ["device_ids": [id], "play": true]) }
    }

    func play(track: Track) {
        if let albumURI = track.album?.uri {
            perform {
                try await self.startPlayback(body: ["context_uri": albumURI, "offset": ["uri": track.uri]])
            }
        } else {
            perform { try await self.startPlayback(body: ["uris": [track.uri]]) }
        }
    }

    func play(playlist: Playlist) {
        perform { try await self.startPlayback(body: ["context_uri": playlist.uri]) }
    }

    /// Plays on the active device; if there is none, on this Mac.
    private func startPlayback(body: [String: Any]?) async throws {
        var query: [String: String] = [:]
        if playback?.device?.isActive != true {
            guard let id = macDevice?.id else {
                throw SpotifyAPIError(status: 0, message: "O player do TinyTune ainda não está pronto.", reason: nil)
            }
            query["device_id"] = id
        }
        try await api.send("PUT", "me/player/play", query: query, json: body)
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        errorMessage = nil
        Task {
            do {
                try await operation()
                try? await Task.sleep(for: .milliseconds(400))
            } catch {
                if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
            }
            await refresh()
        }
    }

    // MARK: - Library & search

    func loadMyPlaylists() async {
        do {
            let page: Paging<Playlist?>? = try await api.get("me/playlists", query: ["limit": "50"])
            myPlaylists = page?.items.compactMap { $0 } ?? []
        } catch {
            if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
        }
    }

    func search() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            trackResults = []
            playlistResults = []
            return
        }
        isSearching = true
        defer { isSearching = false }
        do {
            let response: SearchResponse? = try await api.get(
                "search",
                query: ["q": query, "type": "track,playlist", "limit": "10"]
            )
            guard query == searchText.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            trackResults = response?.tracks?.items ?? []
            playlistResults = response?.playlists?.items.compactMap { $0 } ?? []
        } catch {
            if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }
}
