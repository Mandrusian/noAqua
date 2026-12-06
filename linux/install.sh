#!/bin/sh
set -eu

HOST="${NOAQUA_HOST:-host.docker.internal}"
PORT="${NOAQUA_PORT:-7770}"
BASE="http://${HOST}:${PORT}"

fetch() {
  url="$1"
  out="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$out"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$out" "$url"
  else
    echo "Need curl or wget to install noaqua" >&2
    exit 1
  fi
}

echo "Installing noaqua CLI from ${BASE}..."
fetch "${BASE}/noaqua" /usr/local/bin/noaqua
chmod +x /usr/local/bin/noaqua

if command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1; then
  CC_BIN="$(command -v cc || command -v gcc)"
  if fetch "${BASE}/noaqua-x11-bridge.c" /tmp/noaqua-x11-bridge.c; then
    "$CC_BIN" -O2 /tmp/noaqua-x11-bridge.c -lX11 -lXext -lXtst -lz -o /usr/local/bin/noaqua-x11-bridge 2>/dev/null || true
    rm -f /tmp/noaqua-x11-bridge.c
  fi
fi

echo "Installed /usr/local/bin/noaqua"
echo "Next: noaqua install-deps && noaqua startx i3"
