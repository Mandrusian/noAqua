#!/bin/sh
set -eu

HOST="${NOAQUA_HOST:-host.docker.internal}"
PORT="${NOAQUA_PORT:-7770}"
BASE="http://${HOST}:${PORT}"
PUBLIC_BASE="${NOAQUA_BASE:-https://random.mandrusia.tech}"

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

arch="$(uname -m)"
if fetch "${PUBLIC_BASE}/noaqua-x11-bridge-linux-${arch}" /usr/local/bin/noaqua-x11-bridge 2>/dev/null; then
  if [ -s /usr/local/bin/noaqua-x11-bridge ]; then
    chmod +x /usr/local/bin/noaqua-x11-bridge
    echo "Installed prebuilt /usr/local/bin/noaqua-x11-bridge (${arch})"
  else
    rm -f /usr/local/bin/noaqua-x11-bridge
  fi
fi

if [ ! -x /usr/local/bin/noaqua-x11-bridge ] && (command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1); then
  CC_BIN="$(command -v cc || command -v gcc)"
  if fetch "${BASE}/noaqua-x11-bridge.c" /tmp/noaqua-x11-bridge.c; then
    if ! "$CC_BIN" -O2 /tmp/noaqua-x11-bridge.c -lX11 -lXext -lXtst -lz -o /usr/local/bin/noaqua-x11-bridge; then
      echo "warning: failed to compile noaqua-x11-bridge (missing X11/zlib dev headers?); install them or use x11vnc" >&2
    fi
    rm -f /tmp/noaqua-x11-bridge.c
  fi
fi

echo "Installed /usr/local/bin/noaqua"
echo "Next: noaqua install-deps && noaqua startx"
