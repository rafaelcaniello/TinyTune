import SwiftUI

/// Header with a back button used by the secondary screens.
struct ScreenHeader: View {
    @Environment(PlayerStore.self) private var store
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            IconButton(systemName: "chevron.left", help: "Voltar") { store.route = .main }
            Text(title)
                .font(.headline)
                .lineLimit(1)
            Spacer()
        }
    }
}

/// Artwork, name, subtitle and Play / Shuffle buttons for a playable context.
private struct ContextHeader: View {
    @Environment(PlayerStore.self) private var store
    let contextURI: String
    let name: String
    let subtitle: String?
    let artwork: URL?
    var round = false

    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: artwork, size: 64)
                .clipShape(round ? AnyShape(Circle()) : AnyShape(Rectangle()))
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    Button {
                        store.play(contextURI: contextURI, at: nil)
                    } label: {
                        Label("Tocar", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    Button {
                        store.play(contextURI: contextURI, at: nil, shuffle: true)
                    } label: {
                        Label("Aleatório", systemImage: "shuffle")
                    }
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Loading / error / empty states shared by the detail lists.
private struct DetailStatus: View {
    @Environment(PlayerStore.self) private var store
    let isEmpty: Bool
    let emptyText: String

    var body: some View {
        if store.detailLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
        } else if let error = store.detailError {
            EmptyHint(error)
        } else if isEmpty {
            EmptyHint(emptyText)
        }
    }
}

/// Track list of a playlist or album: tapping a track plays the context from it.
private struct ContextTrackList: View {
    @Environment(PlayerStore.self) private var store
    let contextURI: String
    /// Album tracks come without artwork: use the album's.
    var artwork: URL?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                DetailStatus(isEmpty: store.detailTracks.isEmpty, emptyText: "Nenhuma música.")
                ForEach(Array(store.detailTracks.enumerated()), id: \.offset) { index, track in
                    TrackRow(track: track, artwork: artwork) {
                        store.play(contextURI: contextURI, at: index)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
}

struct PlaylistDetailView: View {
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: "Playlist")
            ContextHeader(
                contextURI: playlist.uri,
                name: playlist.name,
                subtitle: playlist.owner?.displayName,
                artwork: playlist.images?.best(minSize: 120)
            )
            ContextTrackList(contextURI: playlist.uri)
            FooterView()
        }
        .padding(14)
    }
}

struct AlbumDetailView: View {
    let album: AlbumSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: "Álbum")
            ContextHeader(
                contextURI: album.uri,
                name: album.name,
                subtitle: album.subtitle,
                artwork: album.images?.best(minSize: 120)
            )
            ContextTrackList(contextURI: album.uri, artwork: album.images?.best(minSize: 64))
            FooterView()
        }
        .padding(14)
    }
}

struct ArtistDetailView: View {
    @Environment(PlayerStore.self) private var store
    let artist: ArtistSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: "Artista")
            ContextHeader(
                contextURI: artist.uri,
                name: artist.name,
                subtitle: "Tocar = músicas populares do artista",
                artwork: artist.images?.best(minSize: 120),
                round: true
            )
            SectionTitle("Álbuns e singles")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    DetailStatus(isEmpty: store.artistAlbums.isEmpty, emptyText: "Nenhum álbum.")
                    ForEach(store.artistAlbums, id: \.id) { album in
                        AlbumRow(album: album)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            FooterView()
        }
        .padding(14)
    }
}

struct QueueView: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: "Fila")

            if let current = store.currentItem {
                SectionTitle("Tocando agora")
                TrackRow(track: current) {}
            }

            HStack {
                SectionTitle("A seguir")
                Spacer()
                if !store.queue.isEmpty {
                    Text(store.canEditQueue ? "Arraste para a esquerda para remover" : "Remover só tocando neste Mac")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 6)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if store.queueLoading && store.queue.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    } else if store.queue.isEmpty {
                        EmptyHint("Nada na fila. Passe o mouse numa música e clique em + para adicionar.")
                    }
                    ForEach(Array(store.queue.prefix(30).enumerated()), id: \.offset) { index, track in
                        TrackRow(
                            track: track,
                            onRemove: store.canEditQueue ? { store.removeFromQueue(at: index) } : nil
                        ) { store.skipToQueueItem(at: index) }
                        .opacity(store.skippingToQueueIndex.map { index < $0 ? 0.4 : 1 } ?? 1) // dim the tracks being skipped
                    }
                }
            }
            .frame(maxHeight: .infinity)

            FooterView()
        }
        .padding(14)
        .task(id: store.currentItem?.uri) {
            // Refresh the queue when the track changes while it's open.
            await store.loadQueue()
        }
    }
}
