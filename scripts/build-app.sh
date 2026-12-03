#!/usr/bin/env bash
# Compila em release e empacota o TinyTune.app em ./build, com o librespot embutido.
#   ./scripts/build-app.sh            -> gera build/TinyTune.app
#   ./scripts/build-app.sh --install  -> também copia para /Applications
# O app não é adicionado aos itens de login: só abre quando você abrir.
set -euo pipefail
cd "$(dirname "$0")/.."

INSTALL=0
[[ "${1:-}" == "--install" ]] && INSTALL=1

# Prefere o librespot com patches (scripts/build-librespot.sh); senão, o do Homebrew.
LIBRESPOT="vendor/librespot/target/release/librespot"
if [[ ! -x "$LIBRESPOT" ]]; then
    LIBRESPOT="$(command -v librespot || true)"
    echo "Aviso: usando librespot sem patches ($LIBRESPOT). Rode ./scripts/build-librespot.sh" >&2
fi
if [[ -z "$LIBRESPOT" ]]; then
    echo "librespot não encontrado. Rode ./scripts/build-librespot.sh ou: brew install librespot" >&2
    exit 1
fi

swift build -c release

APP="build/TinyTune.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/TinyTune "$APP/Contents/MacOS/TinyTune"
cp -L "$LIBRESPOT" "$APP/Contents/MacOS/librespot"
chmod 755 "$APP/Contents/MacOS/librespot"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/tinytune-event "$APP/Contents/Resources/tinytune-event"
chmod 755 "$APP/Contents/Resources/tinytune-event"

# Assinatura estável: com um certificado fixo o macOS lembra o "Sempre permitir" do
# Keychain entre builds. Ordem: $CODESIGN_IDENTITY, "TinyTune Dev", "Apple Development".
# Sem nenhum, usa assinatura ad-hoc (o Keychain pergunta de novo a cada build).
SIGN="-"
IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null)"
for candidate in "${CODESIGN_IDENTITY:-}" "TinyTune Dev" "Apple Development"; do
    [[ -z "$candidate" ]] && continue
    HASH="$(grep -F "$candidate" <<<"$IDENTITIES" | head -1 | awk '{print $2}' || true)"
    if [[ -n "$HASH" ]]; then
        SIGN="$HASH"
        echo "Assinando com: $candidate"
        break
    fi
done
[[ "$SIGN" == "-" ]] && echo "Aviso: nenhum certificado de assinatura encontrado; usando ad-hoc (veja o README)." >&2
# O librespot é assinado antes do app.
codesign --force --sign "$SIGN" "$APP/Contents/MacOS/librespot" >/dev/null
codesign --force --sign "$SIGN" "$APP" >/dev/null

echo "Pronto: $APP ($(du -sh "$APP" | cut -f1))"

if [[ $INSTALL -eq 1 ]]; then
    pkill -f "TinyTune.app/Contents/MacOS/TinyTune" 2>/dev/null || true
    rm -rf /Applications/TinyTune.app
    cp -R "$APP" /Applications/
    echo "Instalado: /Applications/TinyTune.app"
fi
