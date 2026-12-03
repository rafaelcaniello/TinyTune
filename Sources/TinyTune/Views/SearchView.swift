import SwiftUI

enum SearchFilter: String, CaseIterable {
    case all = "Tudo"
    case tracks = "Músicas"
    case artists = "Artistas"
    case albums = "Álbuns"
    case playlists = "Playlists"
}

struct SearchView: View {
    @Environment(PlayerStore.self) private var store
    @State private var filter: SearchFilter = .all

    /// In "Tudo" each type shows only its first results; a filter shows all of that type.
    private func limit(_ type: SearchFilter, all: Int) -> Int? {
        if filter == type { return nil }
        return filter == .all ? all : 0
    }

    var body: some View {
        @Bindable var store = store

        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Buscar músicas, artistas, álbuns e playlists", text: $store.searchText)
                    .textFieldStyle(.plain)
                if store.isSearching {
                    ProgressView().controlSize(.small)
                } else if !store.searchText.isEmpty {
                    Button {
                        store.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.07)))

            if !store.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                FilterChips(selection: $filter)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if store.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        DJRow()
                        if store.auth.needsReconnect {
                            ReconnectHint()
                        } else if !store.recentContexts.isEmpty {
                            SectionTitle("Tocadas recentemente")
                            ForEach(store.recentContexts, id: \.uri) { recent in
                                ResultRow(
                                    title: recent.name,
                                    subtitle: recent.subtitle,
                                    artwork: recent.imageURL,
                                    round: recent.artist != nil,
                                    showsChevron: recent.canOpen
                                ) { store.open(recent: recent) }
                            }
                        }
                        SectionTitle("Suas playlists")
                        if store.myPlaylists.isEmpty {
                            EmptyHint("Nenhuma playlist encontrada.")
                        }
                        ForEach(store.myPlaylists, id: \.id) { playlist in
                            PlaylistRow(playlist: playlist)
                        }
                    } else {
                        let tracks = store.trackResults.prefix(limit(.tracks, all: 4) ?? .max)
                        let artists = store.artistResults.prefix(limit(.artists, all: 3) ?? .max)
                        let albums = store.albumResults.prefix(limit(.albums, all: 3) ?? .max)
                        let playlists = store.playlistResults.prefix(limit(.playlists, all: 3) ?? .max)

                        if !tracks.isEmpty {
                            SectionTitle("Músicas")
                            ForEach(Array(tracks), id: \.uri) { track in
                                TrackRow(track: track) { store.play(track: track) }
                            }
                        }
                        if !artists.isEmpty {
                            SectionTitle("Artistas")
                            ForEach(Array(artists), id: \.id) { artist in
                                ResultRow(
                                    title: artist.name,
                                    subtitle: "Artista",
                                    artwork: artist.images?.best(minSize: 64),
                                    round: true,
                                    showsChevron: true
                                ) { store.open(artist: artist) }
                            }
                        }
                        if !albums.isEmpty {
                            SectionTitle("Álbuns")
                            ForEach(Array(albums), id: \.id) { album in
                                AlbumRow(album: album)
                            }
                        }
                        if !playlists.isEmpty {
                            SectionTitle("Playlists")
                            ForEach(Array(playlists), id: \.id) { playlist in
                                PlaylistRow(playlist: playlist)
                            }
                        }
                        if !store.isSearching, tracks.isEmpty, artists.isEmpty, albums.isEmpty, playlists.isEmpty {
                            EmptyHint("Nada encontrado.")
                        }
                    }
                }
            }
            // Keep the popover height stable when the filter chips appear.
            .frame(height: store.searchText.trimmingCharacters(in: .whitespaces).isEmpty ? 250 : 218)
        }
        .task(id: store.searchText) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await store.search()
        }
    }
}

private struct FilterChips: View {
    @Binding var selection: SearchFilter

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SearchFilter.allCases, id: \.self) { filter in
                let selected = filter == selection
                Button {
                    selection = filter
                } label: {
                    Text(filter.rawValue)
                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.black : Color.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(selected ? Color.green : Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ReconnectHint: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.secondary)
            Text("Reconecte sua conta para ver as tocadas recentemente.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Reconectar") { store.login() }
                .controlSize(.small)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
    }
}

private struct DJRow: View {
    @Environment(PlayerStore.self) private var store
    @State private var hovering = false

    var body: some View {
        Button(action: store.playDJ) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(LinearGradient(colors: [.purple, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 36, height: 36)
                    .overlay {
                        Image(systemName: store.isPlayingDJ ? "waveform" : "sparkles")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Recomendadas pra você")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(store.isPlayingDJ ? "Tocando agora" : "Mix de músicas escolhidas pelo Spotify")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hovering ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.top, 4)
    }
}

private struct PlaylistRow: View {
    @Environment(PlayerStore.self) private var store
    let playlist: Playlist

    var body: some View {
        ResultRow(
            title: playlist.name,
            subtitle: playlist.owner?.displayName.map { "Playlist · \($0)" } ?? "Playlist",
            artwork: playlist.images?.best(minSize: 64),
            showsChevron: true
        ) { store.open(playlist: playlist) }
    }
}

struct AlbumRow: View {
    @Environment(PlayerStore.self) private var store
    let album: AlbumSummary

    var body: some View {
        ResultRow(
            title: album.name,
            subtitle: album.subtitle,
            artwork: album.images?.best(minSize: 64),
            showsChevron: true
        ) { store.open(album: album) }
    }
}

/// A track row: tap plays; on hover shows ♡ (like) and + (add to queue);
/// right-click offers the same actions. Swipe left → "em seguida" (front of the
/// queue); in the queue screen, swipe left → remove.
struct TrackRow: View {
    @Environment(PlayerStore.self) private var store
    let track: Track
    var artwork: URL?
    var leading: String?
    /// Set in the queue screen: shows a "remove" button and menu item.
    var onRemove: (() -> Void)?
    let action: () -> Void

    init(
        track: Track, artwork: URL? = nil, leading: String? = nil,
        onRemove: (() -> Void)? = nil, action: @escaping () -> Void
    ) {
        self.track = track
        self.artwork = artwork
        self.leading = leading
        self.onRemove = onRemove
        self.action = action
    }

    /// Revealed by swiping left: remove (queue screen) or "em seguida".
    private var trailingSwipe: [SwipeAction] {
        if let onRemove {
            return [SwipeAction(title: "Remover", systemImage: "trash.fill", tint: .red, isDestructive: true, action: onRemove)]
        }
        return [
            SwipeAction(title: "Em seguida", systemImage: "text.line.first.and.arrowtriangle.forward", tint: .green) {
                store.playNext(track)
            },
        ]
    }

    var body: some View {
        ResultRow(
            title: track.name,
            subtitle: track.subtitle,
            artwork: artwork ?? track.artworkURL(minSize: 64),
            trailing: track.durationMs.map(formatTime),
            highlighted: track.uri == store.currentItem?.uri,
            hoverActions: { TrackActions(track: track, onRemove: onRemove) },
            action: action
        )
        .swipeRow(trailing: trailingSwipe)
        .contextMenu {
            TrackMenu(track: track)
            if let onRemove {
                Divider()
                Button("Remover da fila", systemImage: "minus.circle", role: .destructive, action: onRemove)
            }
        }
    }
}

private struct TrackActions: View {
    @Environment(PlayerStore.self) private var store
    let track: Track
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 2) {
            if let liked = store.likes[track.uri] {
                IconButton(
                    systemName: liked ? "heart.fill" : "heart",
                    help: liked ? "Remover das Músicas Curtidas" : "Curtir",
                    size: 12,
                    tint: liked ? .green : .secondary
                ) { store.toggleLike(track) }
            }
            if let onRemove {
                IconButton(systemName: "minus.circle", help: "Remover da fila", size: 12, action: onRemove)
            } else {
                IconButton(systemName: "text.line.first.and.arrowtriangle.forward", help: "Tocar em seguida", size: 12) {
                    store.playNext(track)
                }
            }
        }
    }
}

struct ResultRow<HoverActions: View>: View {
    let title: String
    let subtitle: String
    let artwork: URL?
    var trailing: String?
    var round = false
    var showsChevron = false
    var highlighted = false
    @ViewBuilder var hoverActions: () -> HoverActions
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Artwork(url: artwork, size: 36)
                    .clipShape(round ? AnyShape(Circle()) : AnyShape(Rectangle()))
                if hovering {
                    (round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 4)))
                        .fill(.black.opacity(0.45))
                        .frame(width: 36, height: 36)
                    Image(systemName: showsChevron ? "arrow.up.right" : "play.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(highlighted ? Color.green : Color.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if hovering, HoverActions.self != EmptyView.self {
                hoverActions()
            } else if let trailing {
                Text(trailing)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hovering ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
    }
}

extension ResultRow where HoverActions == EmptyView {
    init(
        title: String, subtitle: String, artwork: URL?, trailing: String? = nil,
        round: Bool = false, showsChevron: Bool = false, highlighted: Bool = false,
        action: @escaping () -> Void
    ) {
        self.init(
            title: title, subtitle: subtitle, artwork: artwork, trailing: trailing,
            round: round, showsChevron: showsChevron, highlighted: highlighted,
            hoverActions: { EmptyView() }, action: action
        )
    }
}

/// Right-click menu for a track.
struct TrackMenu: View {
    @Environment(PlayerStore.self) private var store
    let track: Track

    var body: some View {
        Button("Tocar", systemImage: "play.fill") { store.play(track: track) }
        Button("Tocar em seguida", systemImage: "text.line.first.and.arrowtriangle.forward") { store.playNext(track) }
        if let liked = store.likes[track.uri] {
            Button(liked ? "Remover das Músicas Curtidas" : "Curtir", systemImage: liked ? "heart.slash" : "heart") {
                store.toggleLike(track)
            }
        }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .padding(.horizontal, 6)
    }
}

struct EmptyHint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
    }
}
