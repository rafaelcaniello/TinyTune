#!/usr/bin/env bash
# Compila o librespot embutido no TinyTune: a versão estável fixada (LIBRESPOT_TAG)
# mais os patches em ./patches. Resultado: vendor/librespot/target/release/librespot
#
# Patches atuais:
#   librespot-0.8.0-empty-track-uri.patch  -> PR librespot-org/librespot#1795
#     Ao escolher uma música numa playlist pelo app do Spotify, o comando chega com
#     o URI da faixa vazio e a 0.8.0 começava pela primeira música (issue #1841).
#   librespot-0.8.0-queue-track-shuffle-repeat.patch  -> correção própria
#     Com a música atual vinda da fila (fora da playlist/álbum), desligar o aleatório
#     ou mudar o repetir falhava com "could not find track None in context"
#     (o Spotify mostrava "Restriction violated"). Agora mantém a música atual e
#     refaz as próximas a partir do contexto.
#   librespot-0.8.0-stdin-queue-commands.patch  -> adição própria
#     A Web API não remove itens da fila nem adiciona no começo ("tocar em seguida").
#     Este patch aceita comandos na entrada padrão, usados pelo TinyTune quando a
#     música está tocando neste Mac:
#       remove_queue<TAB>uri<TAB>ocorrência   e   queue_next<TAB>uri
#
# Requer Rust: brew install rust
set -euo pipefail
cd "$(dirname "$0")/.."

LIBRESPOT_TAG="v0.8.0"
SRC="vendor/librespot"

command -v cargo >/dev/null || { echo "cargo não encontrado. Instale com: brew install rust" >&2; exit 1; }

if [[ ! -d "$SRC/.git" ]]; then
    git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$LIBRESPOT_TAG" https://github.com/librespot-org/librespot.git "$SRC"
fi

# Volta ao código original da tag e reaplica os patches (idempotente).
git -C "$SRC" checkout --quiet "$LIBRESPOT_TAG" -- .
git -C "$SRC" clean --quiet -fd -- connect
for patch in patches/librespot-*.patch; do
    echo "Aplicando $(basename "$patch")"
    git -C "$SRC" apply --whitespace=nowarn "$PWD/$patch"
done

(cd "$SRC" && cargo test --quiet --package librespot-connect --lib model::tests)
(cd "$SRC" && cargo build --release --quiet)

echo "Pronto: $SRC/target/release/librespot"
