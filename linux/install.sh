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

install_bridge_bin() {
  name="$1"
  c_file="$2"
  libs="$3"
  dest="/usr/local/bin/${name}"
  arch="$(uname -m)"

  if fetch "${PUBLIC_BASE}/${name}-linux-${arch}" "$dest" 2>/dev/null; then
    if [ -s "$dest" ]; then
      chmod +x "$dest"
      echo "Installed prebuilt ${dest} (${arch})"
      return 0
    fi
    rm -f "$dest"
  fi

  if [ ! -x "$dest" ] && (command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1); then
    CC_BIN="$(command -v cc || command -v gcc)"
    if fetch "${BASE}/${c_file}" "/tmp/${c_file}" 2>/dev/null || fetch "${PUBLIC_BASE}/${c_file}" "/tmp/${c_file}"; then
      if ! "$CC_BIN" -O2 "/tmp/${c_file}" $libs -o "$dest"; then
        echo "warning: failed to compile ${name} (missing dev headers?)" >&2
      fi
      rm -f "/tmp/${c_file}"
    fi
  fi
}

echo "Installing noaqua CLI from ${BASE}..."
fetch "${BASE}/noaqua" /usr/local/bin/noaqua
chmod +x /usr/local/bin/noaqua

install_bridge_bin "noaqua-x11-bridge" "noaqua-x11-bridge.c" "-lX11 -lXext -lXtst -lz"
install_bridge_bin "noaqua-wayland-bridge" "noaqua-wayland-bridge.c" "-lwayland-client -lz"

echo "Installed /usr/local/bin/noaqua"
echo "Next (X11):     noaqua install-deps && noaqua startx"
echo "Next (Wayland): noaqua install-deps --hyprland && noaqua starthyprland"
