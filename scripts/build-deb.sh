#!/bin/bash
# Construye el paquete DEB de una version concreta de Ventoy.
#
# Uso: ./scripts/build-deb.sh [VERSION] [DIR_SALIDA]
#   VERSION     p. ej. 1.1.18 (sin "v"). Por defecto, la ultima publicada.
#   DIR_SALIDA  donde dejar el .deb (por defecto: dist/)
#
# Variables opcionales:
#   GITHUB_TOKEN    evita el limite de peticiones de la API de GitHub
#   UPDATE_CONTROL  si vale 1, actualiza Version/Installed-Size en control/control
#
# No modifica el repositorio salvo con UPDATE_CONTROL=1: todo se construye
# en un directorio temporal.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-}"
OUT_DIR="$(mkdir -p "${2:-$REPO_DIR/dist}" && cd "${2:-$REPO_DIR/dist}" && pwd)"

for cmd in curl jq dpkg-deb md5sum tar; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "Error: falta '$cmd'" >&2; exit 1; }
done

api() {
    local auth=()
    [ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
    curl -fsSL "${auth[@]}" -H "Accept: application/vnd.github+json" "https://api.github.com/$1"
}

if [ -z "$VERSION" ]; then
    RELEASE_JSON=$(api repos/ventoy/Ventoy/releases/latest)
    VERSION=$(jq -r '.tag_name' <<<"$RELEASE_JSON" | sed 's/^v//')
else
    VERSION="${VERSION#v}"
    RELEASE_JSON=$(api "repos/ventoy/Ventoy/releases/tags/v$VERSION")
fi

DOWNLOAD_URL=$(jq -r '[.assets[] | select(.name | endswith("linux.tar.gz")) | .browser_download_url][0] // empty' <<<"$RELEASE_JSON")
if [ -z "$DOWNLOAD_URL" ]; then
    echo "Error: Ventoy $VERSION no publica un ventoy-*-linux.tar.gz" >&2
    exit 2
fi

echo "=== Ventoy $VERSION ==="
echo "Descarga: $DOWNLOAD_URL"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

curl -fL --retry 3 -o "$WORK/ventoy.tar.gz" "$DOWNLOAD_URL"
tar -xzf "$WORK/ventoy.tar.gz" -C "$WORK"
VENTOY_DIR=$(find "$WORK" -mindepth 1 -maxdepth 1 -type d -name 'ventoy-*' | head -1)
[ -d "$VENTOY_DIR" ] || { echo "Error: no se encontro el directorio ventoy-* en el tarball" >&2; exit 1; }

PKG_NAME="ventoy_${VERSION}+deepines_amd64"
PKG="$WORK/$PKG_NAME"
mkdir -p "$PKG/DEBIAN" "$PKG/opt/apps/ventoy"

cp -a "$VENTOY_DIR"/. "$PKG/opt/apps/ventoy/"
cp -a "$REPO_DIR/data/usr" "$PKG/"
find "$PKG/opt/apps/ventoy" -name '*.sh' -exec chmod +x {} +
chmod +x "$PKG"/opt/apps/ventoy/VentoyGUI.* 2>/dev/null || true

INSTALLED_SIZE=$(du -sk --exclude=DEBIAN "$PKG" | cut -f1)

# Metadatos: copia de control/ con la version de este paquete
for f in control postinst prerm; do
    [ -f "$REPO_DIR/control/$f" ] && cp "$REPO_DIR/control/$f" "$PKG/DEBIAN/$f"
done
chmod 755 "$PKG/DEBIAN/postinst" "$PKG/DEBIAN/prerm" 2>/dev/null || true
sed -i "s/^Version:.*/Version: ${VERSION}+deepines/" "$PKG/DEBIAN/control"
sed -i "s/^Installed-Size:.*/Installed-Size: ${INSTALLED_SIZE}/" "$PKG/DEBIAN/control"
# Campos vacios como "Conflicts:" no son validos en un control binario
sed -i '/^[A-Za-z-]*:[[:space:]]*$/d' "$PKG/DEBIAN/control"

# md5sums con rutas relativas sin "./" (formato de dpkg)
(cd "$PKG" && find . -path ./DEBIAN -prune -o -type f -printf '%P\0' | sort -z | xargs -0 md5sum) > "$PKG/DEBIAN/md5sums"

dpkg-deb -Zxz -z9 --build --root-owner-group "$PKG" "$OUT_DIR/$PKG_NAME.deb" >/dev/null

if [ "${UPDATE_CONTROL:-0}" = "1" ]; then
    sed -i "s/^Version:.*/Version: ${VERSION}+deepines/" "$REPO_DIR/control/control"
    sed -i "s/^Installed-Size:.*/Installed-Size: ${INSTALLED_SIZE}/" "$REPO_DIR/control/control"
fi

echo
dpkg-deb --info "$OUT_DIR/$PKG_NAME.deb" | sed -n '/Package:/,/Description:/p'
ls -lh "$OUT_DIR/$PKG_NAME.deb"
echo "PACKAGE_FILE=$OUT_DIR/$PKG_NAME.deb"
