import Foundation
import Observation

/// App state: playback, devices, search and the commands sent to Spotify.
@MainActor
@Observable
final class PlayerStore {
    static let shared = PlayerStore()

    enum Route: Equatable {
        case main, settings, queue
        case playlist(Playlist)
        case album(AlbumSummary)
        case artist(ArtistSummary)
    }

    /// Last track played on any device (from recently-played), used to resume.
    struct LastPlayed {
        let track: Track
        let contextURI: String?
    }

    let auth: SpotifyAuth
    let librespot: LibrespotManager
    /// Mac output volume: what the slider controls while playing here.
    let systemVolume: SystemVolume
    @ObservationIgnored let api: SpotifyAPI

    var route: Route = .main
    private(set) var playback: PlaybackState?
    private(set) var playbackFetchedAt = Date()
    private(set) var devices: [Device] = []
    private(set) var myPlaylists: [Playlist] = []
    private(set) var recentContexts: [RecentContext] = []
    private(set) var lastPlayed: LastPlayed?

    /// Liked state per track URI ("Músicas Curtidas"); missing = not checked yet.
    private(set) var likes: [String: Bool] = [:]

    /// Whether the current track is liked (nil = unknown).
    var isLiked: Bool? { currentItem.flatMap { likes[$0.uri] } }

    // Playlist / album / artist detail
    private(set) var detailTracks: [Track] = []
    private(set) var artistAlbums: [AlbumSummary] = []
    private(set) var detailLoading = false
    private(set) var detailError: String?

    // Queue
    private(set) var queue: [Track] = []
    private(set) var queueLoading = false
    /// Index in `queue` being skipped to (nil when idle).
    private(set) var skippingToQueueIndex: Int?

    /// Short confirmation shown in the footer ("Adicionada à fila").
    private(set) var notice: String?

    var searchText = ""
    private(set) var trackResults: [Track] = []
    private(set) var playlistResults: [Playlist] = []
    private(set) var albumResults: [AlbumSummary] = []
    private(set) var artistResults: [ArtistSummary] = []
    private(set) var isSearching = false

    var errorMessage: String?

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var didAutoTransfer = false
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var isPopoverOpen = false
    @ObservationIgnored private var recentLoadedAt: Date?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var nowPlaying: NowPlayingBridge?
    @ObservationIgnored private var eventRefreshTask: Task<Void, Never>?
    /// Volume events from librespot are ignored until this moment (see handle(_:)).
    @ObservationIgnored private var ignoreVolumeEventsUntil = Date.distantPast

    init() {
        let auth = SpotifyAuth()
        self.auth = auth
        self.api = SpotifyAPI(auth: auth)
        self.librespot = LibrespotManager()
        self.systemVolume = SystemVolume()
    }

    // MARK: - Derived state

    var macDevice: Device? { devices.first { $0.name == LibrespotManager.deviceName } }
    var isPlaying: Bool { playback?.isPlaying ?? false }
    var isPlayingHere: Bool { playback?.device?.name == LibrespotManager.deviceName }
    var currentItem: Track? { playback?.item }
    var shuffleOn: Bool { playback?.shuffleState ?? false }
    var repeatMode: RepeatMode { RepeatMode(rawValue: playback?.repeatState ?? "off") ?? .off }
    var duration: Int { currentItem?.durationMs ?? 0 }
    /// Volume of another Spotify device (phone, speaker) when playing there.
    var remoteVolume: Int? {
        guard !isPlayingHere, playback?.device?.supportsVolume != false else { return nil }
        return playback?.device?.volumePercent
    }

    /// "Música · Artista" while playing; the menu bar scrolls it when long.
    var menuBarTitle: String? {
        guard isPlaying, let item = currentItem else { return nil }
        return item.subtitle.isEmpty ? item.name : "\(item.name) · \(item.subtitle)"
    }

    /// Progress interpolated locally between polls.
    func progress(at date: Date) -> Int {
        guard let base = playback?.progressMs else { return 0 }
        let elapsed = isPlaying ? Int(date.timeIntervalSince(playbackFetchedAt) * 1000) : 0
        return min(base + elapsed, max(duration, 0))
    }

    // MARK: - Session

    func bootstrap() {
        nowPlaying = NowPlayingBridge(store: self)
        librespot.onEvent = { [weak self] event in self?.handle(event) }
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
        recentContexts = []
        recentLoadedAt = nil
        lastPlayed = nil
        likes = [:]
        queue = []
        detailTracks = []
        artistAlbums = []
        nowPlaying?.update()
        trackResults = []
        playlistResults = []
        searchText = ""
        didAutoTransfer = false
        route = .main
    }

    private func startSession() {
        startPlayer()
        startPolling()
        Task {
            await loadRecent(force: true)
            await loadMyPlaylists()
        }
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
                try? await Task.sleep(for: self.nextPollDelay())
            }
        }
    }

    /// Poll often only while the popover is visible. When closed, just keep the
    /// menu bar title current: wake up around the end of the current track.
    private func nextPollDelay() -> Duration {
        if macDevice == nil, librespot.isRunning { return .seconds(4) } // waiting for our device
        if isPopoverOpen { return isPlaying ? .seconds(3) : .seconds(5) }
        // Playing on this Mac: librespot tells us about every change, polling is just a safety net.
        if isPlayingHere, librespot.deliversEvents { return .seconds(60) }
        guard isPlaying else { return .seconds(30) }
        let remainingMs = duration - progress(at: Date())
        let seconds = min(15.0, max(2.0, Double(remainingMs) / 1000 + 1))
        return .milliseconds(Int(seconds * 1000))
    }

    func popoverDidOpen() {
        isPopoverOpen = true
        guard auth.isLoggedIn else { return }
        likes = [:] // liked state may have changed in other apps
        startPolling() // refresh right away
        Task {
            await loadRecent()
            if myPlaylists.isEmpty { await loadMyPlaylists() }
        }
    }

    func popoverDidClose() {
        isPopoverOpen = false
        route = .main
    }

    func refresh() async {
        guard auth.isLoggedIn else { return }
        do {
            let state: PlaybackState? = try await api.get("me/player", query: ["additional_types": "track,episode"])
            playback = state
            playbackFetchedAt = Date()
            nowPlaying?.update()
            if isPopoverOpen, let item = state?.item { await checkLikes([item]) }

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
        quietVolumeEvents()
        _ = try? await api.send("PUT", "me/player", json: ["device_ids": [id], "play": false])
    }

    // MARK: - Player events (librespot --onevent)

    private func handle(_ event: LibrespotManager.Event) {
        switch event.name {
        case "track_changed", "playing", "paused", "seeked", "stopped", "end_of_track", "unavailable":
            if event.name == "track_changed" { quietVolumeEvents() }
            refreshSoon()
        case "loading", "play_request_id_changed", "session_connected":
            quietVolumeEvents()
        case "volume_changed":
            // Volume set from the Spotify app (phone, desktop) → Mac output volume.
            guard let volume = event.volume, Date() >= ignoreVolumeEventsUntil, isPlayingHere else { return }
            systemVolume.set(Float(volume) / 65535)
        default:
            break
        }
    }

    /// Spotify re-sends the device's stored volume when a session starts or
    /// playback moves here; don't let that override the Mac volume.
    private func quietVolumeEvents(for seconds: TimeInterval = 3) {
        ignoreVolumeEventsUntil = max(ignoreVolumeEventsUntil, Date().addingTimeInterval(seconds))
    }

    /// Coalesces bursts of events into one refresh.
    private func refreshSoon() {
        eventRefreshTask?.cancel()
        eventRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    // MARK: - Playback commands

    func togglePlay() {
        // Nothing loaded anywhere (e.g. first open): continue the last thing played.
        guard playback?.item != nil else {
            perform { try await self.resumeLastPlayed() }
            return
        }
        let wasPlaying = isPlaying
        playback?.isPlaying.toggle()
        nowPlaying?.update()
        perform {
            if wasPlaying {
                try await self.api.send("PUT", "me/player/pause")
            } else {
                try await self.startPlayback(body: nil)
            }
        }
    }

    /// 1) Ask Spotify to move the last session to this Mac (keeps track, position
    ///    and queue when Spotify still has it). 2) Otherwise start the last played
    ///    track inside its playlist/album, from recently-played.
    private func resumeLastPlayed() async throws {
        guard let id = macDevice?.id else {
            throw SpotifyAPIError(status: 0, message: "O player do TinyTune ainda não está pronto.", reason: nil)
        }
        quietVolumeEvents()
        _ = try? await api.send("PUT", "me/player", json: ["device_ids": [id], "play": true])
        try? await Task.sleep(for: .milliseconds(900))
        await refresh()
        if isPlaying, playback?.item != nil { return }

        if lastPlayed == nil { await loadRecent(force: true) }
        guard let last = lastPlayed else {
            throw SpotifyAPIError(status: 0, message: "Nada para continuar. Escolha uma música ou playlist.", reason: nil)
        }
        let body: [String: Any] = if let context = last.contextURI {
            ["context_uri": context, "offset": ["uri": last.track.uri]]
        } else {
            ["uris": [last.track.uri]]
        }
        try await api.send("PUT", "me/player/play", query: ["device_id": id], json: body)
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
        nowPlaying?.update()
        perform { try await self.api.send("PUT", "me/player/seek", query: ["position_ms": String(ms)]) }
    }

    func transferHere() {
        guard let id = macDevice?.id else {
            errorMessage = "O player do TinyTune ainda não apareceu no Spotify."
            return
        }
        quietVolumeEvents()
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

    /// Spotify's personal "DJ" playlist. There is no official DJ API: we just
    /// play this context (songs only, no voice) and check that it really started.
    static let djURI = "spotify:playlist:37i9dQZF1EYkqdzj48dyYq"

    var isPlayingDJ: Bool { playback?.context?.uri == Self.djURI }

    func playDJ() {
        errorMessage = nil
        Task {
            do {
                try await startPlayback(body: ["context_uri": Self.djURI])
                try? await Task.sleep(for: .seconds(2))
                await refresh()
                if !(isPlayingDJ && isPlaying) {
                    errorMessage = "O Spotify não iniciou as recomendações agora. Tente de novo em instantes."
                }
            } catch {
                if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
                await refresh()
            }
        }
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

    /// Playlists/albums/artists played recently, newest first (like the official home screen).
    func loadRecent(force: Bool = false) async {
        guard auth.isLoggedIn, !auth.needsReconnect else { return }
        if !force, let loadedAt = recentLoadedAt, Date().timeIntervalSince(loadedAt) < 60 { return }
        recentLoadedAt = Date()
        do {
            let page: Paging<PlayHistoryItem>? = try await api.get("me/player/recently-played", query: ["limit": "50"])
            if let first = page?.items.first {
                lastPlayed = LastPlayed(track: first.track, contextURI: first.context?.uri)
            }
            var seen = Set<String>()
            var latest: [(PlayHistoryContext, Track)] = []
            for item in page?.items ?? [] {
                guard let context = item.context, seen.insert(context.uri).inserted else { continue }
                latest.append((context, item.track))
            }
            var resolved: [RecentContext] = []
            for (context, track) in latest.prefix(8) {
                if let recent = await resolve(context, lastTrack: track) { resolved.append(recent) }
            }
            recentContexts = resolved
        } catch {
            recentLoadedAt = nil
            if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
        }
    }

    private func resolve(_ context: PlayHistoryContext, lastTrack: Track) async -> RecentContext? {
        let id = context.uri.split(separator: ":").last.map(String.init) ?? ""
        switch context.type {
        case "playlist":
            if let playlist: Playlist = try? await api.get(
                "playlists/\(id)", query: ["fields": "id,uri,name,images,owner(display_name)"]
            ) {
                let owner = playlist.owner?.displayName.map { " · \($0)" } ?? ""
                return RecentContext(uri: playlist.uri, name: playlist.name, subtitle: "Playlist\(owner)",
                                     imageURL: playlist.images?.best(minSize: 64), playlist: playlist)
            }
            // Spotify-made playlists (mixes, Discover Weekly…) can't be read by
            // third-party apps, but they can still be played.
            return RecentContext(uri: context.uri, name: "Playlist do Spotify",
                                 subtitle: "Última: \(lastTrack.name)", imageURL: lastTrack.artworkURL(minSize: 64),
                                 playlist: nil)
        case "album":
            guard let album: AlbumSummary = try? await api.get("albums/\(id)") else { return nil }
            let artists = album.artists?.map(\.name).joined(separator: ", ") ?? ""
            return RecentContext(uri: album.uri, name: album.name, subtitle: "Álbum · \(artists)",
                                 imageURL: album.images?.best(minSize: 64), playlist: nil, album: album)
        case "artist":
            guard let artist: ArtistSummary = try? await api.get("artists/\(id)") else { return nil }
            return RecentContext(uri: artist.uri, name: artist.name, subtitle: "Artista",
                                 imageURL: artist.images?.best(minSize: 64), playlist: nil, artist: artist)
        case "collection":
            return RecentContext(uri: context.uri, name: "Músicas Curtidas", subtitle: "Playlist",
                                 imageURL: nil, playlist: nil)
        default:
            return nil
        }
    }

    func play(recent: RecentContext) {
        perform { try await self.startPlayback(body: ["context_uri": recent.uri]) }
    }

    // MARK: - Detail screens (playlist, album, artist)

    func open(recent: RecentContext) {
        if let playlist = recent.playlist { open(playlist: playlist) }
        else if let album = recent.album { open(album: album) }
        else if let artist = recent.artist { open(artist: artist) }
        else { play(recent: recent) }
    }

    func open(playlist: Playlist) {
        let route = Route.playlist(playlist)
        loadDetail(route) {
            // Feb 2026 API: /playlists/{id}/items with the track under "item".
            let page: Paging<PlaylistEntry>? = try await self.api.get(
                "playlists/\(playlist.id)/items", query: ["limit": "100", "additional_types": "track,episode"]
            )
            self.detailTracks = page?.items.compactMap(\.item) ?? []
        } forbidden: {
            "O Spotify só libera as músicas de playlists suas ou colaborativas para apps de terceiros. Você ainda pode tocá-la inteira."
        }
    }

    func open(album: AlbumSummary) {
        loadDetail(.album(album)) {
            let page: Paging<Track>? = try await self.api.get("albums/\(album.id)/tracks", query: ["limit": "50"])
            self.detailTracks = page?.items ?? []
        } forbidden: {
            "Não foi possível abrir este álbum. Você ainda pode tocá-lo inteiro."
        }
    }

    /// Artist screen lists albums and singles (Spotify removed "top tracks" for dev-mode apps in Feb 2026).
    func open(artist: ArtistSummary) {
        loadDetail(.artist(artist)) {
            let page: Paging<AlbumSummary?>? = try await self.api.get(
                "artists/\(artist.id)/albums", query: ["include_groups": "album,single", "limit": "10"]
            )
            self.artistAlbums = page?.items.compactMap { $0 } ?? []
        } forbidden: {
            "Não foi possível carregar os álbuns deste artista."
        }
    }

    private func loadDetail(
        _ route: Route,
        load: @escaping @MainActor () async throws -> Void,
        forbidden: @escaping () -> String
    ) {
        self.route = route
        detailTracks = []
        artistAlbums = []
        detailError = nil
        detailLoading = true
        Task {
            defer { if self.route == route { detailLoading = false } }
            do {
                try await load()
                guard self.route == route else { return }
                await checkLikes(detailTracks)
            } catch let error as SpotifyAPIError where error.status == 403 || error.status == 404 {
                if self.route == route { detailError = forbidden() }
            } catch {
                if !Self.isCancellation(error), self.route == route { detailError = error.localizedDescription }
            }
        }
    }

    /// Plays a context (playlist, album, artist) from `index` (by position, works for local files too).
    func play(contextURI: String, at index: Int?, shuffle: Bool = false) {
        perform {
            if shuffle {
                _ = try? await self.api.send("PUT", "me/player/shuffle", query: ["state": "true"])
            }
            var body: [String: Any] = ["context_uri": contextURI]
            if let index { body["offset"] = ["position": index] }
            try await self.startPlayback(body: body)
        }
    }

    // MARK: - Like (any track)

    /// Fetches the liked state of tracks not checked yet (40 URIs per request).
    func checkLikes(_ tracks: [Track]) async {
        let uris = Array(Set(tracks.map(\.uri).filter { $0.hasPrefix("spotify:track:") && likes[$0] == nil }))
        for start in stride(from: 0, to: uris.count, by: 40) {
            let chunk = Array(uris[start..<min(start + 40, uris.count)])
            guard let result: [Bool] = try? await api.get("me/library/contains", query: ["uris": chunk.joined(separator: ",")]),
                  result.count == chunk.count
            else { continue }
            for (uri, liked) in zip(chunk, result) { likes[uri] = liked }
        }
    }

    func toggleLike() {
        if let item = currentItem { toggleLike(item) }
    }

    func toggleLike(_ track: Track) {
        let uri = track.uri
        guard let liked = likes[uri] else { return }
        likes[uri] = !liked
        Task {
            do {
                try await api.send(liked ? "DELETE" : "PUT", "me/library", query: ["uris": uri])
                showNotice(liked ? "Removida das Músicas Curtidas" : "Adicionada às Músicas Curtidas")
            } catch {
                likes[uri] = liked
                if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
            }
        }
    }

    // MARK: - Queue

    func openQueue() {
        route = .queue
        Task { await loadQueue() }
    }

    func loadQueue() async {
        queueLoading = true
        defer { queueLoading = false }
        do {
            let response: QueueResponse? = try await api.get("me/player/queue")
            queue = response?.queue ?? []
            await checkLikes(queue)
        } catch {
            if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
        }
    }

    /// Jumps to `index` in the queue. The Web API has no "play queue item"
    /// command, so this skips forward `index + 1` times, like pressing "next".
    func skipToQueueItem(at index: Int) {
        guard skippingToQueueIndex == nil, queue.indices.contains(index) else { return }
        let target = queue[index]
        skippingToQueueIndex = index
        errorMessage = nil
        showNotice("Pulando para \(target.name)…")
        Task {
            defer { skippingToQueueIndex = nil }
            do {
                for _ in 0...index {
                    try await api.send("POST", "me/player/next")
                    try? await Task.sleep(for: .milliseconds(150))
                }
                try? await Task.sleep(for: .milliseconds(400))
                await refresh()
                await loadQueue()
            } catch {
                if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
                await refresh()
            }
        }
    }

    /// Whether queue items can be removed: needs our player (the Web API can't do it).
    var canEditQueue: Bool { isPlayingHere && librespot.isRunning }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index) else { return }
        guard canEditQueue else {
            errorMessage = "Para remover da fila, a música precisa estar tocando neste Mac."
            return
        }
        let track = queue[index]
        // Which copy of this track (the same song can be queued more than once).
        let occurrence = queue[..<index].filter { $0.uri == track.uri }.count
        guard librespot.removeFromQueue(uri: track.uri, occurrence: occurrence) else {
            errorMessage = "O player não respondeu. Tente de novo."
            return
        }
        queue.remove(at: index)
        showNotice("Removida da fila: \(track.name)")
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            await loadQueue() // re-sync with what Spotify reports
        }
    }

    /// Adds to the front of the queue. The Web API can only append, so this goes
    /// through our player; elsewhere it falls back to the end of the queue.
    func playNext(_ track: Track) {
        guard playback?.item != nil else {
            addToQueue(track) // nothing playing: starts the track
            return
        }
        guard canEditQueue, librespot.queueNext(uri: track.uri) else {
            addToQueue(track, notice: "\"Em seguida\" só funciona tocando neste Mac. Foi adicionada à fila.")
            return
        }
        showNotice("Toca em seguida: \(track.name)")
        if route == .queue {
            Task {
                try? await Task.sleep(for: .milliseconds(800))
                await loadQueue()
            }
        }
    }

    /// Adds to the queue. With nothing playing anywhere there is no queue to add
    /// to, so the track starts playing on this Mac instead.
    func addToQueue(_ track: Track, notice: String? = nil) {
        Task {
            do {
                if playback?.item == nil {
                    try await startPlayback(body: ["uris": [track.uri]])
                    showNotice("Nada tocando: começou a tocar \(track.name)")
                    try? await Task.sleep(for: .milliseconds(400))
                    await refresh()
                    return
                }
                try await api.send("POST", "me/player/queue", query: ["uri": track.uri])
                showNotice(notice ?? "Adicionada à fila: \(track.name)")
                if route == .queue { await loadQueue() }
            } catch {
                if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
            }
        }
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { notice = nil }
        }
    }

    func search() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            trackResults = []
            playlistResults = []
            albumResults = []
            artistResults = []
            return
        }
        isSearching = true
        defer { isSearching = false }
        do {
            let response: SearchResponse? = try await api.get(
                "search",
                query: ["q": query, "type": "track,artist,album,playlist", "limit": "8"]
            )
            guard query == searchText.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            trackResults = response?.tracks?.items ?? []
            playlistResults = response?.playlists?.items.compactMap { $0 } ?? []
            albumResults = response?.albums?.items.compactMap { $0 } ?? []
            artistResults = response?.artists?.items.compactMap { $0 } ?? []
            await checkLikes(trackResults)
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
