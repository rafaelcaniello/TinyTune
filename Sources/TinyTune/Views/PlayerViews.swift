import SwiftUI

struct NowPlayingView: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        if let item = store.currentItem {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Artwork(url: item.artworkURL(minSize: 120), size: 60)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(2)
                        Text(item.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let liked = store.isLiked {
                        IconButton(
                            systemName: liked ? "heart.fill" : "heart",
                            help: liked ? "Remover das Músicas Curtidas" : "Curtir",
                            size: 15,
                            tint: liked ? .green : .secondary
                        ) { store.toggleLike() }
                    }
                }
                ProgressRow()
            }
        } else if let last = store.lastPlayed {
            Button(action: store.togglePlay) {
                HStack(spacing: 12) {
                    ZStack {
                        Artwork(url: last.track.artworkURL(minSize: 120), size: 60)
                        Circle().fill(.black.opacity(0.5)).frame(width: 30, height: 30)
                        Image(systemName: "play.fill").foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Continuar de onde parou")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(last.track.name)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Text(last.track.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 24))
                    .foregroundStyle(.tertiary)
                Text("Nada tocando agora")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Busque uma música ou escolha uma playlist abaixo.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

struct ProgressRow: View {
    @Environment(PlayerStore.self) private var store
    @State private var dragValue: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = Double(max(store.duration, 1))
            let current = dragValue ?? Double(store.progress(at: context.date))

            VStack(spacing: 2) {
                Slider(
                    value: Binding(get: { current }, set: { dragValue = $0 }),
                    in: 0...duration
                ) { editing in
                    if !editing, let value = dragValue {
                        store.seek(to: Int(value))
                        dragValue = nil
                    }
                }
                .controlSize(.mini)
                .tint(.green)

                HStack {
                    Text(formatTime(Int(current)))
                    Spacer()
                    Text(formatTime(store.duration))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

struct ControlsView: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 18) {
                IconButton(
                    systemName: "shuffle",
                    help: "Aleatório",
                    tint: store.shuffleOn ? .green : .secondary
                ) { store.toggleShuffle() }

                IconButton(systemName: "backward.fill", help: "Anterior", size: 16, tint: .primary) {
                    store.previous()
                }

                Button(action: store.togglePlay) {
                    Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(.white))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                .help(store.isPlaying ? "Pausar" : "Tocar")

                IconButton(systemName: "forward.fill", help: "Próxima", size: 16, tint: .primary) {
                    store.next()
                }

                IconButton(
                    systemName: store.repeatMode == .track ? "repeat.1" : "repeat",
                    help: "Repetir",
                    tint: store.repeatMode == .off ? .secondary : .green
                ) { store.cycleRepeat() }
            }

            if let remote = store.remoteVolume {
                RemoteVolumeRow(volume: remote)
            } else if store.systemVolume.level != nil {
                MacVolumeRow()
            }

            if let other = store.playback?.device, !store.isPlayingHere, store.macDevice != nil {
                Button {
                    store.transferHere()
                } label: {
                    Label("Tocando em \(other.name) · Tocar neste Mac", systemImage: "laptopcomputer")
                        .font(.caption)
                }
                .buttonStyle(.link)
            } else if store.playback == nil, store.macDevice != nil {
                Button {
                    store.transferHere()
                } label: {
                    Label("Tocar neste Mac", systemImage: "laptopcomputer")
                        .font(.caption)
                }
                .buttonStyle(.link)
            }
        }
    }
}

/// Controls the Mac's output volume (same as the keyboard volume keys).
struct MacVolumeRow: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        let volume = store.systemVolume
        let level = Double(volume.level ?? 0)
        HStack(spacing: 8) {
            Button(action: volume.toggleMute) {
                Image(systemName: volume.isMuted || level == 0 ? "speaker.slash.fill" : "speaker.fill")
                    .frame(width: 14)
            }
            .buttonStyle(.plain)
            .help(volume.isMuted ? "Ativar som" : "Silenciar")
            Slider(
                value: Binding(get: { volume.isMuted ? 0 : level }, set: { volume.set(Float($0)) }),
                in: 0...1
            )
            .controlSize(.mini)
            .tint(.secondary)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .help("Volume do Mac")
    }
}

/// Volume of another Spotify Connect device (sent through the Web API).
struct RemoteVolumeRow: View {
    @Environment(PlayerStore.self) private var store
    let volume: Int
    @State private var dragValue: Double?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill")
            Slider(
                value: Binding(get: { dragValue ?? Double(volume) }, set: { dragValue = $0 }),
                in: 0...100
            ) { editing in
                if !editing, let value = dragValue {
                    store.setVolume(Int(value))
                    dragValue = nil
                }
            }
            .controlSize(.mini)
            .tint(.secondary)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}
