# TinyTune

Player do Spotify que mora na barra de menu do macOS. Toca o áudio no próprio Mac **sem abrir o app do Spotify** e usa cerca de 50 MB de memória.

## Funções

- **Barra de menu:** ♪ + "Música · Artista" com largura fixa. Nomes longos rolam de forma contínua.
- **Controles:** tocar e pausar, anterior e próxima, aleatório, repetir (desligado, contexto, faixa), avançar na música e volume.
- **Continuar de onde parou:** com nada tocando, o play retoma a última sessão ou a última música ouvida.
- **Busca** de músicas, artistas, álbuns e playlists, com filtros.
- **Playlists, álbuns e artistas:** abrir e tocar a partir de qualquer faixa. O artista mostra álbuns e singles.
- **Tocadas recentemente**, **Suas playlists** e **Recomendadas pra você**.
- **Curtir** qualquer música: ♡ ao passar o mouse, ou clique com o botão direito.
- **Deslizar para a esquerda** numa música (trackpad ou arrastando com o mouse), o **+** ao passar o mouse ou o clique com o botão direito: **Tocar em seguida**, que coloca a música no começo da fila.
- **Fila:** ver o que vem a seguir, clicar numa música para pular até ela e **deslizar para a esquerda** (ou −) para remover. Remover e "tocar em seguida" funcionam com a música tocando neste Mac.
- **Teclas de mídia** e **Tocando agora** da Central de Controle.
- **Volume do Mac:** o slider controla o volume do sistema. Mudar o volume pelo app do Spotify no celular também muda o volume do Mac.
- **Spotify Connect:** o Mac aparece como o dispositivo **TinyTune** no celular, e dá para transferir a música para cá com "Tocar neste Mac".

## Como funciona

```
┌──────────────────────┐  Web API (controle, busca)  ┌──────────────┐
│ TinyTune (SwiftUI)   │ ──────────────────────────▶ │   Spotify    │
│ barra de menu        │                             │   (nuvem)    │
└──────────┬───────────┘                             └──────┬───────┘
  inicia/encerra │ ▲ eventos (--onevent)                    │ Spotify Connect
           ▼     │                                          ▼
┌──────────────────────┐        áudio 320 kbps       ┌──────────────┐
│ librespot (headless) │ ◀────────────────────────── │  streaming   │
│ dispositivo "TinyTune"                             └──────────────┘
└──────────────────────┘
```

- **App (Swift/SwiftUI + AppKit):** faz o login OAuth com PKCE, mostra a faixa atual e envia comandos pela [Web API](https://developer.spotify.com/documentation/web-api). A tela do popover só existe enquanto ele está aberto.
- **[librespot](https://github.com/librespot-org/librespot):** cliente Spotify Connect sem interface, embutido no `.app`. É iniciado e encerrado junto com o app. Avisa o app a cada evento (troca de faixa, play, pause, volume) por `Resources/tinytune-event`. Com isso, o app quase não precisa consultar a API.

## Requisitos

- macOS 14 ou superior, Xcode ou Swift 6 e Rust (`brew install rust`).
- **Spotify Premium**: os comandos de reprodução da Web API e o librespot só funcionam com Premium.
- Um app no [Spotify for Developers](https://developer.spotify.com/dashboard). Em *Development Mode*, o dono do app precisa ter Premium, e só as contas que ele cadastrar em *User Management* conseguem entrar. Cada pessoa que for compilar o TinyTune deve criar o próprio app e usar o próprio Client ID.

## Configuração

1. **Compile o librespot embutido**: a v0.8.0 estável mais os patches em `patches/`:

   ```bash
   ./scripts/build-librespot.sh
   ```

   | Patch | O que corrige |
   |---|---|
   | `librespot-0.8.0-empty-track-uri.patch` ([librespot#1795](https://github.com/librespot-org/librespot/pull/1795)) | Escolher uma música no meio de uma playlist pelo app do celular começava pela primeira ([#1841](https://github.com/librespot-org/librespot/issues/1841)). |
   | `librespot-0.8.0-queue-track-shuffle-repeat.patch` (correção própria) | Com a música atual vinda da fila, desligar o aleatório ou mudar o repetir falhava ("Restriction violated"). |
   | `librespot-0.8.0-stdin-queue-commands.patch` (adição própria) | Comandos pela entrada padrão (`remove_queue`, `queue_next`) para remover da fila e "tocar em seguida", que a Web API não oferece. |

   Quando sair uma versão oficial com as correções, troque `LIBRESPOT_TAG` no script e remova os patches correspondentes. O de comandos pela entrada padrão é específico do TinyTune.

2. **Crie um app** em [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard):
   - **Redirect URI:** `http://127.0.0.1:8765/callback`
   - **APIs:** marque *Web API*
   - Copie o **Client ID**. Não há client secret, porque o login usa PKCE.

3. **Gere o app e instale** em `/Applications`:

   ```bash
   ./scripts/build-app.sh --install
   ```

   Sem `--install`, o app fica só em `build/TinyTune.app`. O TinyTune **não** abre sozinho no login: abra pelo Launchpad ou pelo Spotlight.

4. Clique no **♪** na barra de menu, cole o Client ID e clique em **Entrar com Spotify**. Logo em seguida, abre uma segunda página: é o login do player (veja abaixo).

Durante o desenvolvimento também dá para usar `swift build` ou abrir o `Package.swift` no Xcode. Sem o `.app`, o app não recebe os eventos do player e só consulta a API.

## Login: app e player

São dois logins, ambos feitos uma única vez:

1. **App:** OAuth com PKCE usando o **seu** Client ID. Libera a Web API para controles, busca, biblioteca e fila. Se uma versão nova pedir permissões a mais, o popover mostra **Reconectar**.
2. **Player (librespot):** o login pelo navegador do próprio librespot. O Spotify só aceita o Spotify Connect com credenciais desse fluxo: com o token do app, o Connect falha com `INVALID_CREDENTIALS`.

As credenciais do player ficam em `~/Library/Application Support/TinyTune/librespot`, com permissão `700`. Se o player der erro, use **Entrar de novo** no aviso do popover ou em **Ajustes**.

## Assinatura (Keychain)

O `build-app.sh` assina com, nesta ordem, `CODESIGN_IDENTITY`, um certificado chamado `TinyTune Dev` ou o seu certificado **Apple Development** (o do Xcode). Com um certificado fixo, o "Sempre permitir" do Keychain vale para todas as builds. Sem nenhum, a assinatura é ad-hoc e o macOS pergunta de novo a cada build.

Para criar um certificado local: **Acesso às Chaves → Assistente de Certificado → Criar um Certificado…** · Nome `TinyTune Dev` · Raiz Autoassinada · Assinatura de Código.

## Como testar

O projeto não tem testes automatizados do app. Os patches do librespot rodam os próprios testes em `build-librespot.sh`. Depois de `./scripts/build-app.sh --install`, confira:

1. **Login:** entrar com o Client ID e autorizar as duas páginas (app e player). Em Ajustes, o player deve ficar como **Pronto**.
2. **Tocar no Mac:** buscar uma música e clicar nela. O som sai pelo Mac, e o nome aparece na barra, rolando se for longo.
3. **Controles:** pausar e tocar, próxima e anterior, aleatório, repetir e arrastar o progresso. Testar também pelas **teclas de mídia** e pela **Central de Controle**.
4. **Continuar:** pausar, fechar e abrir o app, e apertar play. A última música deve voltar.
5. **Celular:** abrir o Spotify no celular, escolher o dispositivo **TinyTune** e:
   - tocar uma música do **meio** de uma playlist. Deve tocar ela, e não a primeira;
   - mudar o volume. O volume do Mac acompanha;
   - adicionar uma música à fila, deixar ela tocar e ligar e desligar o aleatório e o repetir.
6. **Navegação:** abrir uma playlist sua, um álbum e um artista, e tocar a partir de uma faixa no meio.
7. **Fila e curtir:** ♡ e + (tocar em seguida) numa música que não está tocando e conferir na tela da fila (☰).
8. **Deslizar:** numa busca, deslizar uma música para a esquerda (longo: toca em seguida; curto: mostra o botão). Na fila, clicar numa música mais abaixo e deslizar outra para a esquerda para remover. Conferir no celular que a fila mudou.

**Logs:** o log do player fica em `~/Library/Logs/TinyTune/librespot.log`, com detalhes dos comandos do Spotify Connect. Ele é recriado a cada início.

**Diagnóstico de memória:** abra com `open --env TINYTUNE_DEBUG=1 /Applications/TinyTune.app`. O app passa a aceitar as notificações distribuídas `TinyTune.debug.togglePopover`, `TinyTune.debug.next` e `TinyTune.debug.search` (com o texto como `object`), para repetir ações e medir com `footprint <pid>`.

## Consumo

Valores medidos com `footprint`, o mesmo número da coluna "Memória" do Monitor de Atividade:

| Situação | App | librespot |
|---|---|---|
| Recém-aberto | ~25 MB | ~10 MB |
| Depois de 40 aberturas do popover, 30 músicas e 30 buscas | ~45–58 MB, estável | ~13 MB |

## Segurança e privacidade

- Os tokens do Spotify ficam no **Keychain**. O Client ID fica nas preferências locais. Nada disso está no repositório.
- A descoberta na rede local (Zeroconf) do librespot fica **desligada**, então ninguém no seu Wi-Fi assume o player.
- O servidor de retorno do OAuth só escuta em `127.0.0.1` e é fechado logo após o login.
- O librespot é um cliente não oficial. Os termos do Spotify não permitem clientes de terceiros, então use por sua conta.

## Estrutura

```
Sources/TinyTune/
├── App/        entrada do app, item da barra (marquee) e popover
├── Auth/       OAuth PKCE, servidor de loopback e Keychain
├── API/        cliente da Web API e modelos
├── Player/     estado, librespot, eventos, volume do Mac, Tocando agora
└── Views/      telas SwiftUI (player, busca, detalhes, fila, ajustes)
patches/        correções aplicadas ao librespot embutido
scripts/        build do librespot, do .app e do ícone
Resources/      Info.plist, ícone e script de eventos do player
```

## Licença

[MIT](LICENSE). O librespot embutido no `.app` também é MIT ([librespot-org/librespot](https://github.com/librespot-org/librespot)). Os patches em `patches/` são derivados dele. TinyTune não é afiliado ao Spotify.
