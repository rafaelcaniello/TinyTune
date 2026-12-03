import SwiftUI

struct SearchView: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        @Bindable var store = store

        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Buscar músicas e playlists", text: $store.searchText)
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
                                    trailing: nil,
                                    showsChevron: recent.playlist != nil
                                ) {
                                    if let playlist = recent.playlist {
                                        store.open(playlist: playlist)
                                    } else {
                                        store.play(recent: recent)
                                    }
                                }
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
                        if !store.trackResults.isEmpty {
                            SectionTitle("Músicas")
                            ForEach(store.trackResults, id: \.uri) { track in
                                ResultRow(
                                    title: track.name,
                                    subtitle: track.subtitle,
                                    artwork: track.artworkURL(minSize: 64),
                                    trailing: track.durationMs.map(formatTime)
                                ) { store.play(track: track) }
                                .contextMenu { QueueMenuItem(track: track) }
                            }
                        }
                        if !store.playlistResults.isEmpty {
                            SectionTitle("Playlists")
                            ForEach(store.playlistResults, id: \.id) { playlist in
                                PlaylistRow(playlist: playlist)
                            }
                        }
                        if !store.isSearching, store.trackResults.isEmpty, store.playlistResults.isEmpty {
                            EmptyHint("Nada encontrado.")
                        }
                    }
                }
            }
            .frame(height: 250)
        }
        .task(id: store.searchText) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await store.search()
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
            trailing: nil,
            showsChevron: true
        ) { store.open(playlist: playlist) }
    }
}

struct ResultRow: View {
    let title: String
    let subtitle: String
    let artwork: URL?
    let trailing: String?
    var showsChevron = false
    var highlighted = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Artwork(url: artwork, size: 36)
                    if hovering {
                        RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.45))
                            .frame(width: 36, height: 36)
                        Image(systemName: "play.fill")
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
                if let trailing {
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
            .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hovering ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct QueueMenuItem: View {
    @Environment(PlayerStore.self) private var store
    let track: Track

    var body: some View {
        Button("Adicionar à fila", systemImage: "text.badge.plus") { store.addToQueue(track) }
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
