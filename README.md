# TinyTune

Player do Spotify que mora na barra de menu do macOS: tocar e pausar, próxima e anterior, aleatório, repetir, volume, avançar na faixa e busca de músicas e playlists. Tudo sem abrir o app do Spotify.

## Como funciona

```
┌──────────────────────┐  Web API (controle, busca)  ┌──────────────┐
│ TinyTune (SwiftUI)   │ ──────────────────────────▶ │   Spotify    │
│ barra de menu        │                             │   (nuvem)    │
└──────────┬───────────┘                             └──────┬───────┘
           │ inicia/encerra                                 │ Spotify Connect
           ▼                                                ▼
┌──────────────────────┐        áudio 320 kbps       ┌──────────────┐
│ librespot (headless) │ ◀────────────────────────── │  streaming   │
│ dispositivo "TinyTune"                             └──────────────┘
└──────────────────────┘
```

- **App (Swift/SwiftUI, `MenuBarExtra`):** faz o login OAuth com PKCE, mostra a faixa atual e envia comandos pela [Web API](https://developer.spotify.com/documentation/web-api).
- **[librespot](https://github.com/librespot-org/librespot):** cliente Spotify Connect sem interface. Aparece no Spotify como o dispositivo **TinyTune** e toca o áudio no Mac. É iniciado e encerrado junto com o app.

Requer **Spotify Premium**, porque os comandos de reprodução da Web API e o librespot só funcionam com Premium.

## Configuração

1. Compile o librespot que vai embutido no app: a v0.8.0 estável mais os patches em `patches/`. Requer Rust (`brew install rust`):

   ```bash
   ./scripts/build-librespot.sh
   ```

   Patch atual: [librespot#1795](https://github.com/librespot-org/librespot/pull/1795). Sem ele, escolher uma música dentro de uma playlist pelo app do Spotify começava pela primeira música ([#1841](https://github.com/librespot-org/librespot/issues/1841)). Quando sair uma versão oficial com a correção, troque `LIBRESPOT_TAG` no script e remova o patch.

2. Crie um app em [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard):
   - **Redirect URI:** `http://127.0.0.1:8765/callback`
   - **APIs:** marque *Web API*
   - Copie o **Client ID**. Não é preciso client secret, porque o login usa PKCE.

3. Gere o app e instale em `/Applications`:

   ```bash
   ./scripts/build-app.sh --install
   ```

   Sem `--install`, o app fica só em `build/TinyTune.app`. O TinyTune **não** abre sozinho no login: abra pelo Launchpad ou pelo Spotlight.

   A cada nova build, o macOS pede uma vez para o app acessar o Keychain, porque a assinatura é ad-hoc. Clique em **Sempre permitir**.

4. Clique no ícone ♪ na barra de menu, cole o Client ID e toque em **Entrar com Spotify**.

Durante o desenvolvimento também dá para rodar com `swift run` ou abrir o `Package.swift` no Xcode.

## Assinatura estável (opcional, recomendado)

Sem um certificado, cada build tem uma assinatura ad-hoc diferente, e o macOS pede de novo o acesso ao Keychain. O `build-app.sh` usa automaticamente, nesta ordem, `CODESIGN_IDENTITY`, um certificado chamado `TinyTune Dev` ou o seu certificado **Apple Development** (o do Xcode), se existir. Se você não tiver nenhum, crie um certificado local:

1. Abra **Acesso às Chaves** (Keychain Access) → menu **Acesso às Chaves → Assistente de Certificado → Criar um Certificado…**
2. **Nome:** `TinyTune Dev` · **Tipo de identidade:** Raiz Autoassinada · **Tipo de certificado:** Assinatura de Código → **Criar**.

O `build-app.sh` passa a usar esse certificado automaticamente. Para usar outro nome, defina `CODESIGN_IDENTITY`. Na primeira build assinada, clique em **Sempre permitir** no Keychain. Depois disso o macOS não pergunta mais.

## Login do player

São dois logins, ambos feitos uma única vez:

1. **App:** OAuth com PKCE usando o **seu** Client ID. Libera a Web API para controles, busca e playlists.
2. **Player (librespot):** o login pelo navegador do próprio librespot, que abre sozinho logo depois do primeiro. O Spotify só aceita o Spotify Connect com credenciais desse fluxo: com o token do app, a sessão autentica, mas o Connect falha com `INVALID_CREDENTIALS`.

As credenciais do player ficam em `~/Library/Application Support/TinyTune/librespot`, com permissão `700`, e são reaproveitadas nas próximas aberturas. Se o player der erro, use **Entrar de novo** no aviso do popover ou em **Ajustes**.

Consumo medido tocando música (memória do Monitor de Atividade): cerca de 44 MB para o app e 11 MB para o librespot.

## Segurança e privacidade

- Os tokens do Spotify ficam no **Keychain**.
- A descoberta na rede local (Zeroconf) do librespot fica **desligada**, então ninguém no seu Wi-Fi assume o player.
- O servidor de retorno do OAuth só escuta em `127.0.0.1` e é fechado logo após o login.
- O librespot é um cliente não oficial. Os termos do Spotify não permitem clientes de terceiros, então use por sua conta.

## Estrutura

```
Sources/TinyTune/
├── App/        entrada do app e ícone da barra
├── Auth/       OAuth PKCE, servidor de loopback e Keychain
├── API/        cliente da Web API e modelos
├── Player/     estado do player e gerenciamento do librespot
└── Views/      telas SwiftUI (player, busca, onboarding, ajustes)
```
