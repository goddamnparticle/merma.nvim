#!/usr/bin/env sh
# Fetch the self-contained mermaid bundle used by the renderer.
# Usage: ./build.sh [mermaid-version]   (default: latest 11.x)
set -eu

cd "$(dirname "$0")"
VERSION="${1:-${MERMA_MERMAID_VERSION:-11}}"
DEST="renderer/vendor"
mkdir -p "$DEST"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if command -v npm >/dev/null 2>&1 && (cd "$TMP" && npm pack "mermaid@$VERSION" --silent >/dev/null 2>&1); then
  tar -xzf "$TMP"/mermaid-*.tgz -C "$TMP" package/dist/mermaid.min.js
  cp "$TMP/package/dist/mermaid.min.js" "$TMP/out.js"
elif command -v curl >/dev/null 2>&1; then
  curl -fsSL "https://cdn.jsdelivr.net/npm/mermaid@$VERSION/dist/mermaid.min.js" -o "$TMP/out.js"
elif command -v wget >/dev/null 2>&1; then
  wget -qO "$TMP/out.js" "https://cdn.jsdelivr.net/npm/mermaid@$VERSION/dist/mermaid.min.js"
else
  echo "merma.nvim: need npm, curl or wget to fetch mermaid" >&2
  exit 1
fi

cp "$TMP/out.js" "$DEST/.mermaid.min.js.part"
mv -f "$DEST/.mermaid.min.js.part" "$DEST/mermaid.min.js" # same-dir rename: atomic, never half a file
echo "merma.nvim: installed $(head -c 200 "$DEST/mermaid.min.js" | grep -o 'mermaid@[0-9.]*' || echo mermaid) -> $DEST/mermaid.min.js ($(wc -c <"$DEST/mermaid.min.js") bytes)"
