import AppKit
import SwiftUI

struct OnboardingView: View {
    @Environment(PlayerStore.self) private var store

    var body: some View {
        @Bindable var auth = store.auth

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AppIcon(size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("TinyTune").font(.headline)
                    Text("Conecte sua conta do Spotify").font(.caption).foregroundStyle(.secondary)
                }
            }

            Step(number: 1) {
                Text("Crie um app em ")
                    + Text("[developer.spotify.com/dashboard](https://developer.spotify.com/dashboard)")
                    + Text(" marcando **Web API**.")
            }

            Step(number: 2) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Adicione esta Redirect URI:")
                    CopyField(value: SpotifyAuth.redirectURI)
                }
            }

            Step(number: 3) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cole o Client ID:")
                    TextField("Client ID", text: $auth.clientID)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                }
            }

            if store.librespot.binaryPath == nil {
                Label {
                    Text("Instale o player: `brew install librespot`")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.caption)
            }

            if let error = store.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Sair") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                Spacer()
                if auth.isLoggingIn {
                    Button("Cancelar") { auth.cancelLogin() }
                    ProgressView().controlSize(.small)
                } else {
                    Button("Entrar com Spotify") { store.login() }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .disabled(auth.clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .font(.callout)
        .padding(16)
    }
}

struct SettingsView: View {
    @Environment(PlayerStore.self) private var store
    @State private var confirmingQuit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                IconButton(systemName: "chevron.left", help: "Voltar") { store.route = .main }
                Text("Ajustes").font(.headline)
                Spacer()
            }

            GroupBox("Player (librespot)") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Status", value: store.librespot.status.label)
                    LabeledContent("Binário", value: store.librespot.binaryPath ?? "não encontrado")
                    HStack {
                        Button("Reiniciar") { store.startPlayer() }
                        Button("Entrar de novo") { store.reloginPlayer() }
                            .help("Apaga as credenciais do player e abre o login do Spotify no navegador.")
                    }
                    if !store.librespot.logLines.isEmpty {
                        ScrollView {
                            Text(store.librespot.logLines.suffix(12).joined(separator: "\n"))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(height: 90)
                    }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            GroupBox("Conta Spotify") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Client ID", value: store.auth.clientID)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Desconectar", role: .destructive) { store.logout() }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            Spacer(minLength: 0)

            if confirmingQuit {
                QuitConfirmation(isPresented: $confirmingQuit)
            } else {
                HStack {
                    Spacer()
                    Button("Sair do TinyTune") { confirmingQuit = true }
                }
            }
        }
        .padding(14)
    }
}

private struct Step<Content: View>: View {
    let number: Int
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(.green.opacity(0.25)))
            content
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CopyField: View {
    let value: String
    @State private var copied = false

    var body: some View {
        HStack {
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
            Spacer()
            Button(copied ? "Copiado" : "Copiar") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copied = true
            }
            .controlSize(.small)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.07)))
    }
}
