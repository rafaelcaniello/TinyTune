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

struct PlaylistDetailView: View {
    @Environment(PlayerStore.self) private var store
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: "Playlist")

            HStack(spacing: 12) {
                Artwork(url: playlist.images?.best(minSize: 120), size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                    if let owner = playlist.owner?.displayName {
                        Text(owner)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Button {
                            store.play(playlist: playlist, at: nil)
                        } label: {
                            Label("Tocar", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        Button {
                            store.play(playlist: playlist, at: nil, shuffle: true)
                        } label: {
                            Label("Aleatório", systemImage: "shuffle")
                        }
                    }
                    .controlSize(.small)
                }
                Spacer(minLength: 0)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if store.playlistLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    } else if let error = store.playlistError {
                        EmptyHint(error)
                    } else if store.playlistTracks.isEmpty {
                        EmptyHint("Playlist vazia.")
                    }
                    ForEach(Array(store.playlistTracks.enumerated()), id: \.offset) { index, track in
                        ResultRow(
                            title: track.name,
                            subtitle: track.subtitle,
                            artwork: track.artworkURL(minSize: 64),
                            trailing: track.durationMs.map(formatTime),
                            highlighted: track.uri == store.currentItem?.uri
                        ) { store.play(playlist: playlist, at: index) }
                        .contextMenu { QueueMenuItem(track: track) }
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
                ResultRow(
                    title: current.name,
                    subtitle: current.subtitle,
                    artwork: current.artworkURL(minSize: 64),
                    trailing: nil,
                    highlighted: true
                ) {}
            }

            SectionTitle("A seguir")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if store.queueLoading && store.queue.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    } else if store.queue.isEmpty {
                        EmptyHint("Nada na fila. Clique com o botão direito numa música para adicionar.")
                    }
                    ForEach(Array(store.queue.prefix(30).enumerated()), id: \.offset) { _, track in
                        ResultRow(
                            title: track.name,
                            subtitle: track.subtitle,
                            artwork: track.artworkURL(minSize: 64),
                            trailing: track.durationMs.map(formatTime)
                        ) {}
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
