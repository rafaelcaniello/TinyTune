import SwiftUI

struct ContentView: View {
    @Environment(PlayerStore.self) private var store
    /// Height of the main screen; the other screens use the same height so the
    /// popover doesn't change size when navigating.
    @State private var mainHeight: CGFloat = 560

    var body: some View {
        Group {
            if !store.auth.isLoggedIn {
                OnboardingView()
            } else {
                switch store.route {
                case .main:
                    MainView()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { mainHeight = $0 }
                case .settings:
                    SettingsView().frame(height: mainHeight, alignment: .top)
                case .queue:
                    QueueView().frame(height: mainHeight, alignment: .top)
                case .playlist(let playlist):
                    PlaylistDetailView(playlist: playlist).frame(height: mainHeight, alignment: .top)
                case .album(let album):
                    AlbumDetailView(album: album).frame(height: mainHeight, alignment: .top)
                case .artist(let artist):
                    ArtistDetailView(artist: artist).frame(height: mainHeight, alignment: .top)
                }
            }
        }
        .frame(width: 340)
    }
}

struct MainView: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        VStack(spacing: 14) {
            HeaderView()
            PlayerStatusBanner()
            NowPlayingView()
            ControlsView()
            Divider()
            SearchView()
            FooterView()
        }
        .padding(14)
    }
}

struct HeaderView: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(size: 30)
            Text("TinyTune")
                .font(.headline)
            Spacer()
            DeviceBadge()
        }
    }
}

struct DeviceBadge: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        let (color, text): (Color, String) = {
            if store.isPlayingHere { return (.green, "Neste Mac") }
            if let other = store.playback?.device?.name { return (.orange, other) }
            switch store.librespot.status {
            case .running: return (.green, "Pronto")
            case .starting, .waitingForLogin: return (.yellow, "Iniciando")
            case .notInstalled, .failed: return (.red, "Player offline")
            case .stopped: return (.gray, "Parado")
            }
        }()
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
                .lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// Shown while the local player needs attention (sign-in, failure, not installed).
struct PlayerStatusBanner: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        switch store.librespot.status {
        case .waitingForLogin:
            banner(
                icon: "person.badge.key.fill",
                text: "Para tocar neste Mac, autorize o player do TinyTune na página do Spotify que abriu no navegador.",
                button: store.librespot.loginURL == nil ? nil : ("Abrir de novo", { store.librespot.openLoginPage() })
            )
        case .failed(let message):
            banner(
                icon: "exclamationmark.triangle.fill",
                text: "Player: \(message)",
                button: ("Entrar de novo", { store.reloginPlayer() })
            )
        case .notInstalled:
            banner(
                icon: "shippingbox.fill",
                text: "Instale o player com `brew install librespot` e reinicie.",
                button: ("Tentar de novo", { store.startPlayer() })
            )
        case .stopped, .starting, .running:
            EmptyView()
        }
    }

    private func banner(icon: String, text: String, button: (String, () -> Void)?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(.init(text))
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                if let button {
                    Button(button.0, action: button.1)
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
    }
}

/// Inline "are you sure?" for quitting (an NSAlert would close the popover).
struct QuitConfirmation: View {
    @Environment(PlayerStore.self) private var store
    @Binding var isPresented: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "power")
                .foregroundStyle(.secondary)
            Text(store.isPlaying ? "Fechar o TinyTune? A música para." : "Fechar o TinyTune?")
                .font(.caption)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("Cancelar") { isPresented = false }
                .keyboardShortcut(.cancelAction)
            Button("Fechar") { NSApp.terminate(nil) }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.07)))
    }
}

struct FooterView: View {
    @Environment(PlayerStore.self) private var store
    @State private var confirmingQuit = false

    var body: some View {
        if confirmingQuit {
            QuitConfirmation(isPresented: $confirmingQuit)
        } else {
            footer
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let notice = store.notice, store.errorMessage == nil {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .lineLimit(1)
            }
            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .onTapGesture { store.errorMessage = nil }
            }
            Spacer()
            // Toggle buttons: pressing again goes back to the main screen.
            IconButton(
                systemName: "list.bullet",
                help: store.route == .queue ? "Voltar" : "Fila",
                tint: store.route == .queue ? .green : .secondary
            ) {
                if store.route == .queue { store.route = .main } else { store.openQueue() }
            }
            IconButton(
                systemName: "gearshape",
                help: store.route == .settings ? "Voltar" : "Ajustes",
                tint: store.route == .settings ? .green : .secondary
            ) {
                store.route = store.route == .settings ? .main : .settings
            }
            IconButton(systemName: "power", help: "Sair do TinyTune") {
                confirmingQuit = true
            }
        }
    }
}

// MARK: - Shared components

struct AppIcon: View {
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [.green.opacity(0.85), .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

struct IconButton: View {
    let systemName: String
    var help: String = ""
    var size: CGFloat = 14
    var tint: Color = .secondary
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: size + 14, height: size + 14)
                .background(Circle().fill(.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
    }
}

struct Artwork: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            ZStack {
                Color.primary.opacity(0.08)
                Image(systemName: "music.note")
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.12, style: .continuous))
    }
}

func formatTime(_ ms: Int) -> String {
    let seconds = max(ms, 0) / 1000
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}
