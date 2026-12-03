import AppKit
import MediaPlayer

/// Publishes the current track to macOS "Now Playing" (Control Center, lock
/// screen) and receives the keyboard media keys (▶︎⏸ ⏮ ⏭).
///
/// The audio itself comes from the librespot child process, so macOS doesn't
/// know about it on its own: we set `nowPlayingInfo` and `playbackState` so the
/// system routes the media keys to TinyTune.
@MainActor
final class NowPlayingBridge {
    private weak var store: PlayerStore?
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?

    init(store: PlayerStore) {
        self.store = store
        registerCommands()
    }

    func update() {
        guard let store else { return }
        let center = MPNowPlayingInfoCenter.default()

        guard let item = store.currentItem else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.name,
            MPMediaItemPropertyArtist: item.subtitle,
            MPMediaItemPropertyPlaybackDuration: Double(store.duration) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(store.progress(at: Date())) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: store.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = item.album?.name { info[MPMediaItemPropertyAlbumTitle] = album }

        let url = item.artworkURL(minSize: 300)
        if url == artworkURL, let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        } else if url != artworkURL {
            artworkURL = url
            artwork = nil
            if let url { loadArtwork(url) }
        }

        center.nowPlayingInfo = info
        center.playbackState = store.isPlaying ? .playing : .paused
    }

    private func loadArtwork(_ url: URL) {
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = NSImage(data: data),
                  url == artworkURL
            else { return }
            artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            update()
        }
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.onMain { $0.togglePlay() }
            return .success
        }
        center.playCommand.addTarget { [weak self] _ in
            self?.onMain { if !$0.isPlaying { $0.togglePlay() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.onMain { if $0.isPlaying { $0.togglePlay() } }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.onMain { $0.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.onMain { $0.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let ms = Int(event.positionTime * 1000)
            self?.onMain { $0.seek(to: ms) }
            return .success
        }
    }

    /// Command handlers may arrive off the main thread.
    nonisolated private func onMain(_ action: @escaping @MainActor (PlayerStore) -> Void) {
        Task { @MainActor [weak self] in
            if let store = self?.store { action(store) }
        }
    }
}
