import Foundation

// Models decoded with `.convertFromSnakeCase`. Fields are optional where the
// Web API may omit them (e.g. podcast episodes have no artists/album).

struct SpotifyImage: Decodable, Hashable {
    let url: String
    let width: Int?
    let height: Int?
}

extension Array where Element == SpotifyImage {
    /// Smallest image that is still at least `minSize` wide (falls back to the largest).
    func best(minSize: Int) -> URL? {
        let sorted = self.sorted { ($0.width ?? 0) < ($1.width ?? 0) }
        let pick = sorted.first { ($0.width ?? 0) >= minSize } ?? sorted.last
        return pick.flatMap { URL(string: $0.url) }
    }
}

struct Artist: Decodable, Hashable {
    let id: String?
    let name: String
    let uri: String?
}

struct Album: Decodable, Hashable {
    let name: String
    let uri: String?
    let images: [SpotifyImage]?
}

struct Show: Decodable, Hashable {
    let name: String
}

/// A track or a podcast episode.
struct Track: Decodable, Hashable {
    let id: String?
    let uri: String
    let name: String
    let durationMs: Int?
    let artists: [Artist]?
    let album: Album?
    let images: [SpotifyImage]?
    let show: Show?

    var subtitle: String {
        if let artists, !artists.isEmpty {
            return artists.map(\.name).joined(separator: ", ")
        }
        return show?.name ?? ""
    }

    func artworkURL(minSize: Int) -> URL? {
        (album?.images ?? images ?? []).best(minSize: minSize)
    }
}

struct Device: Decodable, Hashable {
    let id: String?
    let name: String
    let type: String
    let isActive: Bool
    var volumePercent: Int?
    let supportsVolume: Bool?
}

struct DevicesResponse: Decodable {
    let devices: [Device]
}

struct PlaybackContext: Decodable, Hashable {
    let uri: String
}

struct PlaybackState: Decodable {
    var device: Device?
    var shuffleState: Bool?
    var repeatState: String?
    var progressMs: Int?
    var isPlaying: Bool
    let item: Track?
    let context: PlaybackContext?
}

struct PlaylistOwner: Decodable, Hashable {
    let displayName: String?
}

struct Playlist: Decodable, Hashable {
    let id: String
    let uri: String
    let name: String
    let images: [SpotifyImage]?
    let owner: PlaylistOwner?
}

struct Paging<T: Decodable>: Decodable {
    let items: [T]
}

struct SearchResponse: Decodable {
    let tracks: Paging<Track>?
    // The search endpoint sometimes returns `null` entries.
    let playlists: Paging<Playlist?>?
    let albums: Paging<AlbumSummary?>?
    let artists: Paging<ArtistSummary?>?
}

/// Album as returned by search, artist albums and recently-played lookups.
struct AlbumSummary: Decodable, Hashable {
    let id: String
    let uri: String
    let name: String
    let images: [SpotifyImage]?
    let artists: [Artist]?
    let releaseDate: String?
    let albumType: String?

    var subtitle: String {
        let year = releaseDate.map { String($0.prefix(4)) }
        let kind = albumType == "single" ? "Single" : "Álbum"
        return [kind, year, artists?.map(\.name).joined(separator: ", ")]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct ArtistSummary: Decodable, Hashable {
    let id: String
    let uri: String
    let name: String
    let images: [SpotifyImage]?
}

enum RepeatMode: String {
    case off, context, track

    var next: RepeatMode {
        switch self {
        case .off: .context
        case .context: .track
        case .track: .off
        }
    }
}

// MARK: - Recently played

struct PlayHistoryContext: Decodable {
    let uri: String
    let type: String
}

struct PlayHistoryItem: Decodable {
    let track: Track
    let context: PlayHistoryContext?
}

/// A playlist, album or artist the user played recently (what the official
/// app shows on its home screen).
struct RecentContext: Hashable {
    let uri: String
    let name: String
    let subtitle: String
    let imageURL: URL?
    /// Set when the item can be opened (playlist readable, album, artist).
    let playlist: Playlist?
    var album: AlbumSummary? = nil
    var artist: ArtistSummary? = nil

    var canOpen: Bool { playlist != nil || album != nil || artist != nil }
}

/// Entry of GET /playlists/{id}/items. Since Feb 2026 the track is under
/// "item" ("track" became a boolean); fall back to an object "track" just in case.
struct PlaylistEntry: Decodable {
    let item: Track?

    private enum CodingKeys: String, CodingKey { case item, track }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = (try? container.decodeIfPresent(Track.self, forKey: .item))
            ?? (try? container.decodeIfPresent(Track.self, forKey: .track))
    }
}

struct QueueResponse: Decodable {
    let queue: [Track]
}
