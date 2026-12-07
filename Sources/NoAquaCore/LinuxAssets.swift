import Foundation

public enum LinuxAssets {
    public static let installScript: String = #"""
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
"""#

    public static let noaquaScript: String = #"""
#!/bin/sh
set -eu

NOAQUA_HOST="${NOAQUA_HOST:-host.docker.internal}"
NOAQUA_PORT="${NOAQUA_PORT:-7770}"
NOAQUA_GEOM="${NOAQUA_GEOM:-1280x800}"
NOAQUA_DISPLAY="${NOAQUA_DISPLAY:-:99}"
NOAQUA_BASE="${NOAQUA_BASE:-https://random.mandrusia.tech}"

usage() {
  cat <<'EOF'
noaqua - stream Linux WMs, DEs, X11, or Wayland to noAqua.app on macOS

Usage:
  noaqua startx [wm_cmd] [--host HOST] [--port PORT] [--geom WxH]
  noaqua startzui [args...] [--host HOST] [--port PORT] [--geom WxH]
  noaqua startwayland [compositor_cmd] [--host HOST] [--port PORT] [--geom WxH]
  noaqua starthyprland [args...] [--host HOST] [--port PORT] [--geom WxH]
  noaqua connect [--display :99] [--host HOST] [--port PORT]
  noaqua install-deps [--wayland|--hyprland]
EOF
}

detect_pkg_mgr() {
  if command -v apk >/dev/null 2>&1; then echo "apk"
  elif command -v apt-get >/dev/null 2>&1; then echo "apt"
  elif command -v pacman >/dev/null 2>&1; then echo "pacman"
  elif command -v dnf >/dev/null 2>&1; then echo "dnf"
  else echo "unknown"
  fi
}

install_deps() {
  mode="${1:-all}"
  mgr="$(detect_pkg_mgr)"
  case "$mgr" in
    apk)
      if [ "$mode" = "wayland" ] || [ "$mode" = "hyprland" ]; then
        apk add --no-cache hyprland foot dbus mesa-dri-gallium mesa-egl font-dejavu \
          wayland-dev zlib-dev gcc musl-dev curl || true
      else
        apk add --no-cache xvfb x11vnc xterm i3wm openbox mesa-dri-gallium font-dejavu dbus \
          gcc musl-dev libx11-dev libxext-dev libxtst-dev zlib-dev curl || true
      fi
      ;;
    apt)
      apt-get update && apt-get install -y xvfb x11vnc xterm i3 dbus-x11 \
        gcc libx11-dev libxext-dev libxtst-dev libwayland-dev zlib1g-dev curl
      ;;
    pacman)
      pacman -Sy --noconfirm xorg-server-xvfb x11vnc xterm i3-wm hyprland gcc libx11 libxext libxtst wayland zlib curl
      ;;
    dnf)
      dnf install -y xorg-x11-server-Xvfb x11vnc xterm i3 gcc libX11-devel libXext-devel libXtst-devel wayland-devel zlib-devel curl
      ;;
    *)
      echo "Unsupported package manager. Install Xvfb/x11vnc or a Wayland compositor (hyprland/sway) + wayland-client." >&2
      exit 1
      ;;
  esac
}

fetch_file() {
  url="$1"
  out="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$out"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$out" "$url"
  else
    return 1
  fi
}

ensure_bridge() {
  if command -v noaqua-x11-bridge >/dev/null 2>&1; then
    return 0
  fi
  if [ -x /usr/local/bin/noaqua-x11-bridge ]; then
    return 0
  fi

  arch="$(uname -m)"
  if fetch_file "${NOAQUA_BASE}/noaqua-x11-bridge-linux-${arch}" /usr/local/bin/noaqua-x11-bridge 2>/dev/null; then
    if [ -s /usr/local/bin/noaqua-x11-bridge ]; then
      chmod +x /usr/local/bin/noaqua-x11-bridge
      if /usr/local/bin/noaqua-x11-bridge --help >/dev/null 2>&1 || [ "$?" -eq 1 ]; then
        return 0
      fi
    fi
    rm -f /usr/local/bin/noaqua-x11-bridge
  fi

  if command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1; then
    CC_BIN="$(command -v cc || command -v gcc)"
    TMP_C="/tmp/noaqua-x11-bridge.c"
    if fetch_file "http://${NOAQUA_HOST}:${NOAQUA_PORT}/noaqua-x11-bridge.c" "$TMP_C" 2>/dev/null || \
       fetch_file "${NOAQUA_BASE}/noaqua-x11-bridge.c" "$TMP_C" 2>/dev/null; then
      if [ -s "$TMP_C" ]; then
        "$CC_BIN" -O2 "$TMP_C" -lX11 -lXext -lXtst -lz -o /usr/local/bin/noaqua-x11-bridge || true
        rm -f "$TMP_C"
      fi
    fi
  fi
}

ensure_wayland_bridge() {
  if command -v noaqua-wayland-bridge >/dev/null 2>&1; then
    return 0
  fi
  if [ -x /usr/local/bin/noaqua-wayland-bridge ]; then
    return 0
  fi

  arch="$(uname -m)"
  if fetch_file "${NOAQUA_BASE}/noaqua-wayland-bridge-linux-${arch}" /usr/local/bin/noaqua-wayland-bridge 2>/dev/null; then
    if [ -s /usr/local/bin/noaqua-wayland-bridge ]; then
      chmod +x /usr/local/bin/noaqua-wayland-bridge
      if /usr/local/bin/noaqua-wayland-bridge --help >/dev/null 2>&1; then
        return 0
      fi
    fi
    rm -f /usr/local/bin/noaqua-wayland-bridge
  fi

  if command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1; then
    CC_BIN="$(command -v cc || command -v gcc)"
    TMP_C="/tmp/noaqua-wayland-bridge.c"
    if fetch_file "http://${NOAQUA_HOST}:${NOAQUA_PORT}/noaqua-wayland-bridge.c" "$TMP_C" 2>/dev/null || \
       fetch_file "${NOAQUA_BASE}/noaqua-wayland-bridge.c" "$TMP_C" 2>/dev/null; then
      if [ -s "$TMP_C" ]; then
        "$CC_BIN" -O2 "$TMP_C" -lwayland-client -lz -o /usr/local/bin/noaqua-wayland-bridge || true
        rm -f "$TMP_C"
      fi
    fi
  fi
}

stream_display() {
  disp="$1"
  name="$2"
  ensure_bridge
  if command -v noaqua-x11-bridge >/dev/null 2>&1; then
    exec noaqua-x11-bridge --display "$disp" --host "$NOAQUA_HOST" --port "$NOAQUA_PORT" --name "$name"
  elif [ -x /usr/local/bin/noaqua-x11-bridge ]; then
    exec /usr/local/bin/noaqua-x11-bridge --display "$disp" --host "$NOAQUA_HOST" --port "$NOAQUA_PORT" --name "$name"
  elif command -v x11vnc >/dev/null 2>&1; then
    exec x11vnc -display "$disp" -connect "${NOAQUA_HOST}:${NOAQUA_PORT}" -nopw -forever -shared -noxdamage
  else
    echo "Neither noaqua-x11-bridge nor x11vnc is installed. Run: noaqua install-deps" >&2
    exit 1
  fi
}

start_x_session() {
  wm_cmd="$1"
  if [ -z "$wm_cmd" ]; then
    if command -v i3 >/dev/null 2>&1; then wm_cmd="i3"
    elif command -v openbox >/dev/null 2>&1; then wm_cmd="openbox"
    elif command -v fluxbox >/dev/null 2>&1; then wm_cmd="fluxbox"
    elif command -v xfce4-session >/dev/null 2>&1; then wm_cmd="xfce4-session"
    elif command -v xterm >/dev/null 2>&1; then wm_cmd="xterm"
    else
      echo "No WM found. Pass a command like 'noaqua startx i3' or run 'noaqua install-deps'." >&2
      exit 1
    fi
  fi

  if ! command -v Xvfb >/dev/null 2>&1; then
    echo "Xvfb not found. Run: noaqua install-deps" >&2
    exit 1
  fi

  Xvfb "$NOAQUA_DISPLAY" -screen 0 "${NOAQUA_GEOM}x24" -ac +extension GLX +render -noreset >/tmp/noaqua-xvfb.log 2>&1 &
  XVFB_PID=$!
  trap 'kill "$XVFB_PID" 2>/dev/null || true' EXIT INT TERM
  sleep 0.6

  DISPLAY="$NOAQUA_DISPLAY" sh -c "$wm_cmd" >/tmp/noaqua-wm.log 2>&1 &
  sleep 0.4
  stream_display "$NOAQUA_DISPLAY" "$(echo "$wm_cmd" | awk '{print $1}')"
}

start_wayland_session() {
  comp_cmd="$1"
  if [ -z "$comp_cmd" ]; then
    if command -v Hyprland >/dev/null 2>&1; then comp_cmd="Hyprland"
    elif command -v hyprland >/dev/null 2>&1; then comp_cmd="hyprland"
    elif command -v sway >/dev/null 2>&1; then comp_cmd="sway"
    elif command -v labwc >/dev/null 2>&1; then comp_cmd="labwc"
    elif command -v river >/dev/null 2>&1; then comp_cmd="river"
    else
      echo "No Wayland compositor found. Pass a command or run: noaqua install-deps --hyprland" >&2
      exit 1
    fi
  fi

  ensure_wayland_bridge
  BRIDGE_BIN="$(command -v noaqua-wayland-bridge || echo /usr/local/bin/noaqua-wayland-bridge)"
  if [ ! -x "$BRIDGE_BIN" ]; then
    echo "noaqua-wayland-bridge is not installed and failed to build. Check wayland-dev/zlib-dev." >&2
    exit 1
  fi

  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg-noaqua}"
  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR"
  rm -f "$XDG_RUNTIME_DIR"/wayland-* 2>/dev/null || true

  # Headless backends for Aquamarine (Hyprland) & wlroots (Sway/Labwc/River)
  export AQ_BACKEND="${AQ_BACKEND:-headless}"
  export AQ_NO_MODIFIERS="${AQ_NO_MODIFIERS:-1}"
  export WLR_BACKENDS="${WLR_BACKENDS:-headless}"
  export WLR_LIBINPUT_NO_DEVICES=1
  export WLR_RENDERER_ALLOW_SOFTWARE=1

  if [ ! -e /dev/dri/renderD128 ] && [ ! -e /dev/dri/card0 ]; then
    export LIBGL_ALWAYS_SOFTWARE="${LIBGL_ALWAYS_SOFTWARE:-1}"
    export GALLIUM_DRIVER="${GALLIUM_DRIVER:-llvmpipe}"
  fi

  launch_cmd="$comp_cmd"
  if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-run-session >/dev/null 2>&1; then
    launch_cmd="dbus-run-session -- $comp_cmd"
  fi

  sh -c "$launch_cmd" >/tmp/noaqua-wayland.log 2>&1 &
  COMP_PID=$!
  trap 'kill "$COMP_PID" 2>/dev/null || true' EXIT INT TERM

  wl_sock=""
  i=0
  while [ "$i" -lt 60 ]; do
    for s in "$XDG_RUNTIME_DIR"/wayland-*; do
      if [ -S "$s" ]; then
        wl_sock="$(basename "$s")"
        break
      fi
    done
    [ -n "$wl_sock" ] && break
    if ! kill -0 "$COMP_PID" 2>/dev/null; then
      echo "Compositor exited early. Log (/tmp/noaqua-wayland.log):" >&2
      cat /tmp/noaqua-wayland.log >&2 || true
      exit 1
    fi
    sleep 0.1
    i=$((i + 1))
  done

  if [ -z "$wl_sock" ]; then
    echo "Timed out waiting for Wayland socket in $XDG_RUNTIME_DIR. Log:" >&2
    cat /tmp/noaqua-wayland.log >&2 || true
    exit 1
  fi

  export WAYLAND_DISPLAY="$wl_sock"

  case "$comp_cmd" in
    *Hyprland*|*hyprland*)
      if command -v hyprctl >/dev/null 2>&1; then
        hyprctl output create headless >/dev/null 2>&1 || true
        hyprctl keyword monitor "HEADLESS-1,${NOAQUA_GEOM}@60,0x0,1" >/dev/null 2>&1 || true
      fi
      ;;
  esac

  sess_name="$(echo "$comp_cmd" | awk '{print $1}')"
  exec "$BRIDGE_BIN" --display "$WAYLAND_DISPLAY" --host "$NOAQUA_HOST" --port "$NOAQUA_PORT" --name "$sess_name"
}

parse_flags() {
  REMAINING=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --host) NOAQUA_HOST="$2"; shift 2 ;;
      --port) NOAQUA_PORT="$2"; shift 2 ;;
      --geom) NOAQUA_GEOM="$2"; shift 2 ;;
      --display) NOAQUA_DISPLAY="$2"; shift 2 ;;
      *) REMAINING="$REMAINING $1"; shift ;;
    esac
  done
}

[ "$#" -gt 0 ] || { usage; exit 1; }
cmd="$1"
shift

case "$cmd" in
  install-deps)
    case "${1:-}" in
      --wayland) install_deps wayland ;;
      --hyprland) install_deps hyprland ;;
      *) install_deps all ;;
    esac
    ;;
  startx)
    parse_flags "$@"
    wm="$(echo "$REMAINING" | sed 's/^ *//')"
    start_x_session "$wm"
    ;;
  startzui)
    parse_flags "$@"
    zui_args="$(echo "$REMAINING" | sed 's/^ *//')"
    if command -v zuiwm >/dev/null 2>&1; then
      zui_bin="zuiwm"
    elif command -v startzui >/dev/null 2>&1; then
      zui_bin="startzui"
    elif command -v zui >/dev/null 2>&1; then
      zui_bin="zui"
    else
      echo "Neither zuiwm, startzui, nor zui was found in PATH." >&2
      exit 1
    fi
    if [ -n "$zui_args" ]; then
      zui_cmd="$zui_bin $zui_args"
    else
      zui_cmd="$zui_bin"
    fi
    if [ "$zui_bin" = "zuiwm" ] && [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-run-session >/dev/null 2>&1; then
      zui_cmd="dbus-run-session -- $zui_cmd"
    fi
    start_x_session "$zui_cmd"
    ;;
  startwayland)
    parse_flags "$@"
    comp="$(echo "$REMAINING" | sed 's/^ *//')"
    start_wayland_session "$comp"
    ;;
  starthyprland)
    parse_flags "$@"
    h_args="$(echo "$REMAINING" | sed 's/^ *//')"
    if command -v Hyprland >/dev/null 2>&1; then
      h_bin="Hyprland"
    elif command -v hyprland >/dev/null 2>&1; then
      h_bin="hyprland"
    else
      echo "Hyprland not found. On Alpine run: noaqua install-deps --hyprland" >&2
      exit 1
    fi
    if [ -n "$h_args" ]; then
      start_wayland_session "$h_bin $h_args"
    else
      start_wayland_session "$h_bin"
    fi
    ;;
  connect)
    parse_flags "$@"
    stream_display "$NOAQUA_DISPLAY" "x11-${NOAQUA_DISPLAY}"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    echo "Unknown command: $cmd" >&2
    usage
    exit 1
    ;;
esac
"""#

    public static let x11BridgeC: String = #"""
/*
 * noaqua-x11-bridge.c - Minimal C99 X11 -> NADP streaming bridge
 * Compile on Alpine/Linux:
 *   cc -O2 noaqua-x11-bridge.c -lX11 -lXext -lXtst -lz -o noaqua-x11-bridge
 */
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ipc.h>
#include <sys/shm.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/XShm.h>
#include <X11/extensions/XTest.h>
#include <X11/keysym.h>

static int send_all(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = send(fd, buf + off, len - off, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                struct timespec ts = {0, 1000000};
                nanosleep(&ts, NULL);
                continue;
            }
            return -1;
        }
        off += (size_t)n;
    }
    return 0;
}

static void put_u16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v >> 8);
    p[1] = (uint8_t)(v & 0xff);
}

static void put_u32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xff);
    p[1] = (uint8_t)((v >> 16) & 0xff);
    p[2] = (uint8_t)((v >> 8) & 0xff);
    p[3] = (uint8_t)(v & 0xff);
}

static uint16_t get_u16(const uint8_t *p) {
    return (uint16_t)((p[0] << 8) | p[1]);
}

static uint32_t get_u32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static int send_packet(int fd, uint8_t type, const uint8_t *payload, uint32_t len) {
    uint8_t hdr[5];
    hdr[0] = type;
    put_u32(hdr + 1, len);
    if (send_all(fd, hdr, 5) < 0) return -1;
    if (len > 0 && send_all(fd, payload, len) < 0) return -1;
    return 0;
}

static int connect_tcp(const char *host, const char *port) {
    struct addrinfo hints, *res = NULL, *rp = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, port, &hints, &res) != 0) return -1;
    int fd = -1;
    for (rp = res; rp != NULL; rp = rp->ai_next) {
        fd = socket(rp->ai_family, rp->ai_socktype, rp->ai_protocol);
        if (fd < 0) continue;
        if (connect(fd, rp->ai_addr, rp->ai_addrlen) == 0) break;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    return fd;
}

static KeySym unicode_to_keysym(uint32_t uc, uint16_t mac_keycode) {
    switch (mac_keycode) {
        case 36: return XK_Return;
        case 48: return XK_Tab;
        case 49: return XK_space;
        case 51: return XK_BackSpace;
        case 53: return XK_Escape;
        case 123: return XK_Left;
        case 124: return XK_Right;
        case 125: return XK_Down;
        case 126: return XK_Up;
        case 117: return XK_Delete;
        default: break;
    }
    if (uc >= 0x20 && uc <= 0x7e) return (KeySym)uc;
    if (uc == '\r' || uc == '\n') return XK_Return;
    if (uc == '\t') return XK_Tab;
    return NoSymbol;
}

static void handle_input_packet(Display *dpy, uint8_t type, const uint8_t *payload, uint32_t len, int fd) {
    if (type == 0x03 && len == 10) { /* POINTER */
        uint16_t x = get_u16(payload);
        uint16_t y = get_u16(payload + 2);
        uint8_t kind = payload[4];
        uint8_t btn = payload[5];
        int16_t sy = (int16_t)get_u16(payload + 8);
        XTestFakeMotionEvent(dpy, -1, (int)x, (int)y, CurrentTime);
        if (kind == 1 || kind == 2) {
            unsigned int xbtn = (btn == 1) ? 3 : (btn == 2 ? 2 : 1);
            XTestFakeButtonEvent(dpy, xbtn, kind == 1 ? True : False, CurrentTime);
        } else if (kind == 3 && sy != 0) {
            unsigned int sbtn = (sy > 0) ? 4 : 5;
            XTestFakeButtonEvent(dpy, sbtn, True, CurrentTime);
            XTestFakeButtonEvent(dpy, sbtn, False, CurrentTime);
        }
        XFlush(dpy);
    } else if (type == 0x04 && len == 8) { /* KEY */
        uint16_t keycode = get_u16(payload);
        uint32_t scalar = get_u32(payload + 2);
        Bool is_down = payload[6] != 0 ? True : False;
        KeySym ks = unicode_to_keysym(scalar, keycode);
        if (ks != NoSymbol) {
            KeyCode kc = XKeysymToKeycode(dpy, ks);
            if (kc != 0) {
                XTestFakeKeyEvent(dpy, kc, is_down, CurrentTime);
                XFlush(dpy);
            }
        }
    } else if (type == 0x07 && len == 8) { /* PING */
        send_packet(fd, 0x08, payload, 8);
    }
}

int main(int argc, char **argv) {
    const char *disp_name = getenv("DISPLAY");
    const char *host = "host.docker.internal";
    const char *port = "7770";
    const char *session_name = "x11-session";

    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--display") && i + 1 < argc) disp_name = argv[++i];
        else if (!strcmp(argv[i], "--host") && i + 1 < argc) host = argv[++i];
        else if (!strcmp(argv[i], "--port") && i + 1 < argc) port = argv[++i];
        else if (!strcmp(argv[i], "--name") && i + 1 < argc) session_name = argv[++i];
    }

    Display *dpy = XOpenDisplay(disp_name);
    if (!dpy) {
        fprintf(stderr, "Failed to open X display %s\n", disp_name ? disp_name : "(null)");
        return 1;
    }
    int screen = DefaultScreen(dpy);
    Window root = RootWindow(dpy, screen);
    int width = DisplayWidth(dpy, screen);
    int height = DisplayHeight(dpy, screen);

    int fd = connect_tcp(host, port);
    if (fd < 0) {
        fprintf(stderr, "Failed to connect to noAqua at %s:%s\n", host, port);
        XCloseDisplay(dpy);
        return 1;
    }

    const uint8_t magic[5] = {'N', 'A', 'D', 'P', 1};
    if (send_all(fd, magic, 5) < 0) return 1;

    char hello[256];
    snprintf(hello, sizeof(hello),
             "{\"sessionName\":\"%s\",\"width\":%d,\"height\":%d,\"kind\":\"x11\"}",
             session_name, width, height);
    send_packet(fd, 0x01, (const uint8_t *)hello, (uint32_t)strlen(hello));

    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    XShmSegmentInfo shminfo;
    XImage *img = XShmCreateImage(dpy, DefaultVisual(dpy, screen), DefaultDepth(dpy, screen),
                                  ZPixmap, NULL, &shminfo, (unsigned int)width, (unsigned int)height);
    int use_shm = 0;
    if (img) {
        shminfo.shmid = shmget(IPC_PRIVATE, (size_t)img->bytes_per_line * (size_t)img->height, IPC_CREAT | 0777);
        if (shminfo.shmid >= 0) {
            shminfo.shmaddr = img->data = shmat(shminfo.shmid, 0, 0);
            shminfo.readOnly = False;
            if (XShmAttach(dpy, &shminfo)) use_shm = 1;
        }
    }

    size_t raw_size = (size_t)width * (size_t)height * 4;
    uint8_t *bgra = malloc(raw_size);
    uint8_t *prev = malloc(raw_size);
    uLongf comp_bound = compressBound((uLong)raw_size);
    uint8_t *pkt_buf = malloc(9 + comp_bound);
    memset(prev, 0x55, raw_size);

    uint8_t rx_buf[65536];
    size_t rx_len = 0;
    int frame_counter = 0;

    while (1) {
        ssize_t r = recv(fd, rx_buf + rx_len, sizeof(rx_buf) - rx_len, 0);
        if (r == 0) break;
        if (r > 0) {
            rx_len += (size_t)r;
            while (rx_len >= 5) {
                uint8_t mtype = rx_buf[0];
                uint32_t mlen = get_u32(rx_buf + 1);
                if (rx_len < 5 + mlen) break;
                handle_input_packet(dpy, mtype, rx_buf + 5, mlen, fd);
                size_t rem = rx_len - (5 + mlen);
                if (rem > 0) memmove(rx_buf, rx_buf + 5 + mlen, rem);
                rx_len = rem;
            }
        }

        XImage *src = NULL;
        if (use_shm) {
            XShmGetImage(dpy, root, img, 0, 0, AllPlanes);
            src = img;
        } else {
            src = XGetImage(dpy, root, 0, 0, (unsigned int)width, (unsigned int)height, AllPlanes, ZPixmap);
        }

        if (src) {
            for (int y = 0; y < height; y++) {
                memcpy(bgra + (size_t)y * (size_t)width * 4,
                       src->data + (size_t)y * (size_t)src->bytes_per_line,
                       (size_t)width * 4);
            }
            if (!use_shm) XDestroyImage(src);

            if (frame_counter % 30 == 0 || memcmp(bgra, prev, raw_size) != 0) {
                memcpy(prev, bgra, raw_size);
                put_u16(pkt_buf + 0, 0);
                put_u16(pkt_buf + 2, 0);
                put_u16(pkt_buf + 4, (uint16_t)width);
                put_u16(pkt_buf + 6, (uint16_t)height);
                uLongf clen = comp_bound;
                if (compress2(pkt_buf + 9, &clen, bgra, (uLong)raw_size, Z_BEST_SPEED) == Z_OK) {
                    pkt_buf[8] = 1; /* zlibBGRA */
                    if (send_packet(fd, 0x02, pkt_buf, (uint32_t)(9 + clen)) < 0) break;
                }
            }
            frame_counter++;
        }
        struct timespec ts = {0, 16666667};
        nanosleep(&ts, NULL);
    }

    if (use_shm) {
        XShmDetach(dpy, &shminfo);
        shmdt(shminfo.shmaddr);
        shmctl(shminfo.shmid, IPC_RMID, 0);
        XDestroyImage(img);
    }
    free(bgra);
    free(prev);
    free(pkt_buf);
    close(fd);
    XCloseDisplay(dpy);
    return 0;
}
"""#

    public static let waylandBridgeC: String = #"""
/*
 * noaqua-wayland-bridge.c - Self-contained C99 Wayland -> NADP streaming bridge
 * Supports Hyprland, Sway, River, Labwc, Cage, and any wlr-screencopy compositor.
 *
 * Compile dynamically on any Linux:
 *   cc -O2 noaqua-wayland-bridge.c -lwayland-client -lz -o noaqua-wayland-bridge
 * Compile statically on Alpine:
 *   gcc -O2 -static noaqua-wayland-bridge.c -lwayland-client -lffi -lz -o noaqua-wayland-bridge
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#include <wayland-client.h>

/* ---- Inline Wayland protocol definitions (wlr-screencopy, wlr-virtual-pointer, virtual-keyboard) ---- */

struct zwlr_screencopy_manager_v1;
struct zwlr_screencopy_frame_v1;
struct zwlr_virtual_pointer_manager_v1;
struct zwlr_virtual_pointer_v1;
struct zwp_virtual_keyboard_manager_v1;
struct zwp_virtual_keyboard_v1;

extern const struct wl_interface wl_output_interface;
extern const struct wl_interface wl_buffer_interface;
extern const struct wl_interface wl_seat_interface;

static const struct wl_interface zwlr_screencopy_frame_v1_interface;
static const struct wl_interface zwlr_screencopy_manager_v1_interface;
static const struct wl_interface zwlr_virtual_pointer_v1_interface;
static const struct wl_interface zwlr_virtual_pointer_manager_v1_interface;
static const struct wl_interface zwp_virtual_keyboard_v1_interface;
static const struct wl_interface zwp_virtual_keyboard_manager_v1_interface;

static const struct wl_interface *sc_mgr_capture_types[] = {
    &zwlr_screencopy_frame_v1_interface, NULL, &wl_output_interface
};
static const struct wl_interface *sc_mgr_capture_region_types[] = {
    &zwlr_screencopy_frame_v1_interface, NULL, &wl_output_interface, NULL, NULL, NULL, NULL
};
static const struct wl_message sc_mgr_requests[] = {
    { "capture_output", "nio", sc_mgr_capture_types },
    { "capture_output_region", "nioiiii", sc_mgr_capture_region_types },
    { "destroy", "", NULL }
};
static const struct wl_interface zwlr_screencopy_manager_v1_interface = {
    "zwlr_screencopy_manager_v1", 3, 3, sc_mgr_requests, 0, NULL
};

static const struct wl_interface *sc_frame_copy_types[] = { &wl_buffer_interface };
static const struct wl_interface *null_types_4[] = { NULL, NULL, NULL, NULL };
static const struct wl_message sc_frame_requests[] = {
    { "copy", "o", sc_frame_copy_types },
    { "destroy", "", NULL },
    { "copy_with_damage", "2o", sc_frame_copy_types }
};
static const struct wl_message sc_frame_events[] = {
    { "buffer", "uuuu", null_types_4 },
    { "flags", "u", null_types_4 },
    { "ready", "uuu", null_types_4 },
    { "failed", "", NULL },
    { "damage", "2uuuu", null_types_4 },
    { "linux_dmabuf", "3uuu", null_types_4 },
    { "buffer_done", "3", NULL }
};
static const struct wl_interface zwlr_screencopy_frame_v1_interface = {
    "zwlr_screencopy_frame_v1", 3, 3, sc_frame_requests, 7, sc_frame_events
};

static const struct wl_interface *vp_mgr_create_types[] = {
    &wl_seat_interface, &zwlr_virtual_pointer_v1_interface
};
static const struct wl_interface *vp_mgr_create_out_types[] = {
    &wl_seat_interface, &wl_output_interface, &zwlr_virtual_pointer_v1_interface
};
static const struct wl_message vp_mgr_requests[] = {
    { "create_virtual_pointer", "?on", vp_mgr_create_types },
    { "destroy", "", NULL },
    { "create_virtual_pointer_with_output", "2?o?on", vp_mgr_create_out_types }
};
static const struct wl_interface zwlr_virtual_pointer_manager_v1_interface = {
    "zwlr_virtual_pointer_manager_v1", 2, 3, vp_mgr_requests, 0, NULL
};

static const struct wl_interface *null_types_5[] = { NULL, NULL, NULL, NULL, NULL };
static const struct wl_message vp_requests[] = {
    { "motion", "uff", null_types_5 },
    { "motion_absolute", "uuuuu", null_types_5 },
    { "button", "uuu", null_types_5 },
    { "axis", "uuf", null_types_5 },
    { "frame", "", NULL },
    { "axis_source", "u", null_types_5 },
    { "axis_stop", "uu", null_types_5 },
    { "axis_discrete", "uufi", null_types_5 },
    { "destroy", "", NULL }
};
static const struct wl_interface zwlr_virtual_pointer_v1_interface = {
    "zwlr_virtual_pointer_v1", 2, 9, vp_requests, 0, NULL
};

static const struct wl_interface *vk_mgr_create_types[] = {
    &wl_seat_interface, &zwp_virtual_keyboard_v1_interface
};
static const struct wl_message vk_mgr_requests[] = {
    { "create_virtual_keyboard", "on", vk_mgr_create_types }
};
static const struct wl_interface zwp_virtual_keyboard_manager_v1_interface = {
    "zwp_virtual_keyboard_manager_v1", 1, 1, vk_mgr_requests, 0, NULL
};

static const struct wl_message vk_requests[] = {
    { "keymap", "uhu", null_types_4 },
    { "key", "uuu", null_types_4 },
    { "modifiers", "uuuu", null_types_4 },
    { "destroy", "", NULL }
};
static const struct wl_interface zwp_virtual_keyboard_v1_interface = {
    "zwp_virtual_keyboard_v1", 1, 4, vk_requests, 0, NULL
};

struct zwlr_screencopy_frame_v1_listener {
    void (*buffer)(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t format, uint32_t width, uint32_t height, uint32_t stride);
    void (*flags)(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t flags);
    void (*ready)(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t tv_sec_hi, uint32_t tv_sec_lo, uint32_t tv_nsec);
    void (*failed)(void *data, struct zwlr_screencopy_frame_v1 *frame);
    void (*damage)(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t x, uint32_t y, uint32_t width, uint32_t height);
    void (*linux_dmabuf)(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t format, uint32_t width, uint32_t height);
    void (*buffer_done)(void *data, struct zwlr_screencopy_frame_v1 *frame);
};

static struct zwlr_screencopy_frame_v1 *sc_capture_output(struct zwlr_screencopy_manager_v1 *mgr, int32_t overlay_cursor, struct wl_output *output) {
    return (struct zwlr_screencopy_frame_v1 *)wl_proxy_marshal_constructor(
        (struct wl_proxy *)mgr, 0, &zwlr_screencopy_frame_v1_interface, NULL, overlay_cursor, output);
}

static void sc_frame_copy(struct zwlr_screencopy_frame_v1 *frame, struct wl_buffer *buf) {
    wl_proxy_marshal((struct wl_proxy *)frame, 0, buf);
}

static void sc_frame_destroy(struct zwlr_screencopy_frame_v1 *frame) {
    wl_proxy_marshal((struct wl_proxy *)frame, 1);
    wl_proxy_destroy((struct wl_proxy *)frame);
}

static struct zwlr_virtual_pointer_v1 *vp_create(struct zwlr_virtual_pointer_manager_v1 *mgr, struct wl_seat *seat) {
    return (struct zwlr_virtual_pointer_v1 *)wl_proxy_marshal_constructor(
        (struct wl_proxy *)mgr, 0, &zwlr_virtual_pointer_v1_interface, seat, NULL);
}

static void vp_motion_absolute(struct zwlr_virtual_pointer_v1 *vp, uint32_t time, uint32_t x, uint32_t y, uint32_t x_ext, uint32_t y_ext) {
    wl_proxy_marshal((struct wl_proxy *)vp, 1, time, x, y, x_ext, y_ext);
}

static void vp_button(struct zwlr_virtual_pointer_v1 *vp, uint32_t time, uint32_t button, uint32_t state) {
    wl_proxy_marshal((struct wl_proxy *)vp, 2, time, button, state);
}

static void vp_axis(struct zwlr_virtual_pointer_v1 *vp, uint32_t time, uint32_t axis, wl_fixed_t value) {
    wl_proxy_marshal((struct wl_proxy *)vp, 3, time, axis, value);
}

static void vp_frame(struct zwlr_virtual_pointer_v1 *vp) {
    wl_proxy_marshal((struct wl_proxy *)vp, 4);
}

static struct zwp_virtual_keyboard_v1 *vk_create(struct zwp_virtual_keyboard_manager_v1 *mgr, struct wl_seat *seat) {
    return (struct zwp_virtual_keyboard_v1 *)wl_proxy_marshal_constructor(
        (struct wl_proxy *)mgr, 0, &zwp_virtual_keyboard_v1_interface, seat, NULL);
}

static void vk_keymap(struct zwp_virtual_keyboard_v1 *vk, uint32_t format, int32_t fd, uint32_t size) {
    wl_proxy_marshal((struct wl_proxy *)vk, 0, format, fd, size);
}

static void vk_key(struct zwp_virtual_keyboard_v1 *vk, uint32_t time, uint32_t key, uint32_t state) {
    wl_proxy_marshal((struct wl_proxy *)vk, 1, time, key, state);
}

static void vk_modifiers(struct zwp_virtual_keyboard_v1 *vk, uint32_t dep, uint32_t lat, uint32_t lock, uint32_t group) {
    wl_proxy_marshal((struct wl_proxy *)vk, 2, dep, lat, lock, group);
}

/* ---- Minimal US XKB keymap for virtual keyboard ---- */
static const char *kMinimalXKBKeymap =
"xkb_keymap {\n"
"xkb_keycodes \"evdev\" {\n"
"  minimum = 8; maximum = 255;\n"
"  <ESC> = 9; <AE01> = 10; <AE02> = 11; <AE03> = 12; <AE04> = 13; <AE05> = 14;\n"
"  <AE06> = 15; <AE07> = 16; <AE08> = 17; <AE09> = 18; <AE10> = 19; <AE11> = 20; <AE12> = 21;\n"
"  <BKSP> = 22; <TAB> = 23;\n"
"  <AD01> = 24; <AD02> = 25; <AD03> = 26; <AD04> = 27; <AD05> = 28; <AD06> = 29;\n"
"  <AD07> = 30; <AD08> = 31; <AD09> = 32; <AD10> = 33; <AD11> = 34; <AD12> = 35;\n"
"  <RTRN> = 36; <LCTL> = 37;\n"
"  <AC01> = 38; <AC02> = 39; <AC03> = 40; <AC04> = 41; <AC05> = 42; <AC06> = 43;\n"
"  <AC07> = 44; <AC08> = 45; <AC09> = 46; <AC10> = 47; <AC11> = 48; <TLDE> = 49;\n"
"  <LFSH> = 50; <BKSL> = 51;\n"
"  <AB01> = 52; <AB02> = 53; <AB03> = 54; <AB04> = 55; <AB05> = 56; <AB06> = 57;\n"
"  <AB07> = 58; <AB08> = 59; <AB09> = 60; <AB10> = 61;\n"
"  <LALT> = 64; <SPCE> = 65;\n"
"  <UP> = 111; <LEFT> = 113; <RGHT> = 114; <DOWN> = 116; <DELE> = 119; <LWIN> = 133;\n"
"};\n"
"xkb_types \"basic\" {\n"
"  virtual_modifiers Alt, Super;\n"
"  type \"ONE_LEVEL\" { modifiers = none; level_name[Level1] = \"Any\"; };\n"
"  type \"TWO_LEVEL\" { modifiers = Shift; map[Shift] = Level2; level_name[Level1] = \"Base\"; level_name[Level2] = \"Shift\"; };\n"
"  type \"ALPHABETIC\" { modifiers = Shift; map[Shift] = Level2; level_name[Level1] = \"Base\"; level_name[Level2] = \"Caps\"; };\n"
"};\n"
"xkb_compatibility \"basic\" { interpret Any+AnyOf(all) { action = SetMods(modifiers=modMapMods); }; };\n"
"xkb_symbols \"us\" {\n"
"  key <ESC> { [ Escape ] };\n"
"  key <AE01> { [ 1, exclam ] }; key <AE02> { [ 2, at ] }; key <AE03> { [ 3, numbersign ] };\n"
"  key <AE04> { [ 4, dollar ] }; key <AE05> { [ 5, percent ] }; key <AE06> { [ 6, asciicircum ] };\n"
"  key <AE07> { [ 7, ampersand ] }; key <AE08> { [ 8, asterisk ] }; key <AE09> { [ 9, parenleft ] };\n"
"  key <AE10> { [ 0, parenright ] }; key <AE11> { [ minus, underscore ] }; key <AE12> { [ equal, plus ] };\n"
"  key <BKSP> { [ BackSpace ] }; key <TAB> { [ Tab ] };\n"
"  key <AD01> { [ q, Q ] }; key <AD02> { [ w, W ] }; key <AD03> { [ e, E ] }; key <AD04> { [ r, R ] };\n"
"  key <AD05> { [ t, T ] }; key <AD06> { [ y, Y ] }; key <AD07> { [ u, U ] }; key <AD08> { [ i, I ] };\n"
"  key <AD09> { [ o, O ] }; key <AD10> { [ p, P ] }; key <AD11> { [ bracketleft, braceleft ] }; key <AD12> { [ bracketright, braceright ] };\n"
"  key <RTRN> { [ Return ] }; key <LCTL> { [ Control_L ] };\n"
"  key <AC01> { [ a, A ] }; key <AC02> { [ s, S ] }; key <AC03> { [ d, D ] }; key <AC04> { [ f, F ] };\n"
"  key <AC05> { [ g, G ] }; key <AC06> { [ h, H ] }; key <AC07> { [ j, J ] }; key <AC08> { [ k, K ] };\n"
"  key <AC09> { [ l, L ] }; key <AC10> { [ semicolon, colon ] }; key <AC11> { [ apostrophe, quotedbl ] }; key <TLDE> { [ grave, asciitilde ] };\n"
"  key <LFSH> { [ Shift_L ] }; key <BKSL> { [ backslash, bar ] };\n"
"  key <AB01> { [ z, Z ] }; key <AB02> { [ x, X ] }; key <AB03> { [ c, C ] }; key <AB04> { [ v, V ] };\n"
"  key <AB05> { [ b, B ] }; key <AB06> { [ n, N ] }; key <AB07> { [ m, M ] };\n"
"  key <AB08> { [ comma, less ] }; key <AB09> { [ period, greater ] }; key <AB10> { [ slash, question ] };\n"
"  key <LALT> { [ Alt_L ] }; key <SPCE> { [ space ] };\n"
"  key <UP> { [ Up ] }; key <LEFT> { [ Left ] }; key <RGHT> { [ Right ] }; key <DOWN> { [ Down ] };\n"
"  key <DELE> { [ Delete ] }; key <LWIN> { [ Super_L ] };\n"
"  modifier_map Shift { <LFSH> };\n"
"  modifier_map Control { <LCTL> };\n"
"  modifier_map Mod1 { <LALT> };\n"
"  modifier_map Mod4 { <LWIN> };\n"
"};\n"
"};\n";

/* ---- Helpers ---- */

static uint32_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)((uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL);
}

static int create_shm_fd(size_t size) {
    int fd = -1;
#ifdef __NR_memfd_create
    fd = (int)syscall(__NR_memfd_create, "noaqua-wl", 1 /* MFD_CLOEXEC */);
#endif
    if (fd < 0) {
        char name[64];
        snprintf(name, sizeof(name), "/noaqua-wl-%d-%u", (int)getpid(), now_ms());
        fd = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
        if (fd >= 0) shm_unlink(name);
    }
    if (fd < 0) return -1;
    if (ftruncate(fd, (off_t)size) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static int send_all(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = send(fd, buf + off, len - off, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                struct timespec ts = {0, 1000000};
                nanosleep(&ts, NULL);
                continue;
            }
            return -1;
        }
        off += (size_t)n;
    }
    return 0;
}

static void put_u16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v >> 8);
    p[1] = (uint8_t)(v & 0xff);
}

static void put_u32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xff);
    p[1] = (uint8_t)((v >> 16) & 0xff);
    p[2] = (uint8_t)((v >> 8) & 0xff);
    p[3] = (uint8_t)(v & 0xff);
}

static uint16_t get_u16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }
static uint32_t get_u32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static int send_packet(int fd, uint8_t type, const uint8_t *payload, uint32_t len) {
    uint8_t hdr[5];
    hdr[0] = type;
    put_u32(hdr + 1, len);
    if (send_all(fd, hdr, 5) < 0) return -1;
    if (len > 0 && send_all(fd, payload, len) < 0) return -1;
    return 0;
}

static int connect_tcp(const char *host, const char *port) {
    struct addrinfo hints, *res = NULL, *rp = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, port, &hints, &res) != 0) return -1;
    int fd = -1;
    for (rp = res; rp != NULL; rp = rp->ai_next) {
        fd = socket(rp->ai_family, rp->ai_socktype, rp->ai_protocol);
        if (fd < 0) continue;
        if (connect(fd, rp->ai_addr, rp->ai_addrlen) == 0) break;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    return fd;
}

/* ---- Bridge state ---- */

typedef struct {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_shm *shm;
    struct wl_output *output;
    struct wl_seat *seat;
    struct zwlr_screencopy_manager_v1 *sc_mgr;
    struct zwlr_virtual_pointer_manager_v1 *vp_mgr;
    struct zwlr_virtual_pointer_v1 *vp;
    struct zwp_virtual_keyboard_manager_v1 *vk_mgr;
    struct zwp_virtual_keyboard_v1 *vk;

    struct zwlr_screencopy_frame_v1 *cur_frame;
    struct wl_buffer *wl_buf;
    void *shm_data;
    size_t shm_size;
    uint32_t buf_fmt;
    uint32_t buf_w;
    uint32_t buf_h;
    uint32_t buf_stride;
    uint32_t frame_flags;
    int frame_pending;
    int frame_ready;
    int frame_failed;

    int sock_fd;
    int hello_sent;
    const char *session_name;

    uint8_t *bgra;
    uint8_t *prev;
    uint8_t *pkt_buf;
    size_t raw_size;
    uLongf comp_bound;
    int frame_counter;
} Bridge;

static void free_shm(Bridge *b) {
    if (b->wl_buf) { wl_buffer_destroy(b->wl_buf); b->wl_buf = NULL; }
    if (b->shm_data) { munmap(b->shm_data, b->shm_size); b->shm_data = NULL; }
    b->shm_size = 0;
}

static int ensure_shm(Bridge *b, uint32_t fmt, uint32_t w, uint32_t h, uint32_t stride) {
    size_t need = (size_t)stride * (size_t)h;
    if (b->wl_buf && b->buf_w == w && b->buf_h == h && b->buf_stride == stride && b->buf_fmt == fmt) {
        return 0;
    }
    free_shm(b);
    int fd = create_shm_fd(need);
    if (fd < 0) return -1;
    void *ptr = mmap(NULL, need, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (ptr == MAP_FAILED) { close(fd); return -1; }
    struct wl_shm_pool *pool = wl_shm_create_pool(b->shm, fd, (int32_t)need);
    b->wl_buf = wl_shm_pool_create_buffer(pool, 0, (int32_t)w, (int32_t)h, (int32_t)stride, fmt);
    wl_shm_pool_destroy(pool);
    close(fd);
    b->shm_data = ptr;
    b->shm_size = need;
    b->buf_fmt = fmt;
    b->buf_w = w;
    b->buf_h = h;
    b->buf_stride = stride;

    size_t rsz = (size_t)w * (size_t)h * 4;
    if (rsz != b->raw_size) {
        free(b->bgra); free(b->prev); free(b->pkt_buf);
        b->raw_size = rsz;
        b->bgra = malloc(rsz);
        b->prev = malloc(rsz);
        b->comp_bound = compressBound((uLong)rsz);
        b->pkt_buf = malloc(9 + b->comp_bound);
        if (b->prev) memset(b->prev, 0x55, rsz);
    }
    return 0;
}

static void on_sc_buffer(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t fmt, uint32_t w, uint32_t h, uint32_t stride) {
    Bridge *b = (Bridge *)data;
    if (ensure_shm(b, fmt, w, h, stride) == 0) {
        sc_frame_copy(frame, b->wl_buf);
    } else {
        b->frame_failed = 1;
    }
}

static void on_sc_flags(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t flags) {
    (void)frame;
    ((Bridge *)data)->frame_flags = flags;
}

static void on_sc_ready(void *data, struct zwlr_screencopy_frame_v1 *frame, uint32_t hi, uint32_t lo, uint32_t ns) {
    (void)frame; (void)hi; (void)lo; (void)ns;
    Bridge *b = (Bridge *)data;
    b->frame_ready = 1;
    b->frame_pending = 0;
}

static void on_sc_failed(void *data, struct zwlr_screencopy_frame_v1 *frame) {
    (void)frame;
    Bridge *b = (Bridge *)data;
    b->frame_failed = 1;
    b->frame_pending = 0;
}

static void on_sc_damage(void *d, struct zwlr_screencopy_frame_v1 *f, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    (void)d; (void)f; (void)x; (void)y; (void)w; (void)h;
}
static void on_sc_dmabuf(void *d, struct zwlr_screencopy_frame_v1 *f, uint32_t fmt, uint32_t w, uint32_t h) {
    (void)d; (void)f; (void)fmt; (void)w; (void)h;
}
static void on_sc_bufdone(void *d, struct zwlr_screencopy_frame_v1 *f) { (void)d; (void)f; }

static const struct zwlr_screencopy_frame_v1_listener sc_listener = {
    .buffer = on_sc_buffer,
    .flags = on_sc_flags,
    .ready = on_sc_ready,
    .failed = on_sc_failed,
    .damage = on_sc_damage,
    .linux_dmabuf = on_sc_dmabuf,
    .buffer_done = on_sc_bufdone
};

static void on_global(void *data, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t ver) {
    Bridge *b = (Bridge *)data;
    if (!strcmp(iface, wl_shm_interface.name)) {
        b->shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
    } else if (!strcmp(iface, wl_output_interface.name) && !b->output) {
        b->output = wl_registry_bind(reg, name, &wl_output_interface, 1);
    } else if (!strcmp(iface, wl_seat_interface.name) && !b->seat) {
        b->seat = wl_registry_bind(reg, name, &wl_seat_interface, 1);
    } else if (!strcmp(iface, zwlr_screencopy_manager_v1_interface.name)) {
        b->sc_mgr = wl_registry_bind(reg, name, &zwlr_screencopy_manager_v1_interface, ver < 3 ? ver : 3);
    } else if (!strcmp(iface, zwlr_virtual_pointer_manager_v1_interface.name)) {
        b->vp_mgr = wl_registry_bind(reg, name, &zwlr_virtual_pointer_manager_v1_interface, 1);
    } else if (!strcmp(iface, zwp_virtual_keyboard_manager_v1_interface.name)) {
        b->vk_mgr = wl_registry_bind(reg, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
    }
}

static void on_global_remove(void *data, struct wl_registry *reg, uint32_t name) {
    (void)data; (void)reg; (void)name;
}

static const struct wl_registry_listener reg_listener = {
    .global = on_global,
    .global_remove = on_global_remove
};

/* ---- Evdev key mapping ---- */

static uint32_t map_evdev_key(uint16_t mac_kc, uint32_t uc, int *need_shift) {
    *need_shift = 0;
    switch (mac_kc) {
        case 36: return 28;  /* ENTER */
        case 48: return 15;  /* TAB */
        case 49: return 57;  /* SPACE */
        case 51: return 14;  /* BACKSPACE */
        case 53: return 1;   /* ESC */
        case 117: return 111; /* DELETE */
        case 123: return 105; /* LEFT */
        case 124: return 106; /* RIGHT */
        case 125: return 108; /* DOWN */
        case 126: return 103; /* UP */
        default: break;
    }
    if (uc >= 'A' && uc <= 'Z') { *need_shift = 1; uc = uc - 'A' + 'a'; }
    switch (uc) {
        case '1': return 2;  case '!': *need_shift = 1; return 2;
        case '2': return 3;  case '@': *need_shift = 1; return 3;
        case '3': return 4;  case '#': *need_shift = 1; return 4;
        case '4': return 5;  case '$': *need_shift = 1; return 5;
        case '5': return 6;  case '%': *need_shift = 1; return 6;
        case '6': return 7;  case '^': *need_shift = 1; return 7;
        case '7': return 8;  case '&': *need_shift = 1; return 8;
        case '8': return 9;  case '*': *need_shift = 1; return 9;
        case '9': return 10; case '(': *need_shift = 1; return 10;
        case '0': return 11; case ')': *need_shift = 1; return 11;
        case '-': return 12; case '_': *need_shift = 1; return 12;
        case '=': return 13; case '+': *need_shift = 1; return 13;
        case 'q': return 16; case 'w': return 17; case 'e': return 18; case 'r': return 19;
        case 't': return 20; case 'y': return 21; case 'u': return 22; case 'i': return 23;
        case 'o': return 24; case 'p': return 25;
        case '[': return 26; case '{': *need_shift = 1; return 26;
        case ']': return 27; case '}': *need_shift = 1; return 27;
        case 'a': return 30; case 's': return 31; case 'd': return 32; case 'f': return 33;
        case 'g': return 34; case 'h': return 35; case 'j': return 36; case 'k': return 37;
        case 'l': return 38;
        case ';': return 39; case ':': *need_shift = 1; return 39;
        case '\'': return 40; case '"': *need_shift = 1; return 40;
        case '`': return 41; case '~': *need_shift = 1; return 41;
        case '\\': return 43; case '|': *need_shift = 1; return 43;
        case 'z': return 44; case 'x': return 45; case 'c': return 46; case 'v': return 47;
        case 'b': return 48; case 'n': return 49; case 'm': return 50;
        case ',': return 51; case '<': *need_shift = 1; return 51;
        case '.': return 52; case '>': *need_shift = 1; return 52;
        case '/': return 53; case '?': *need_shift = 1; return 53;
        case ' ': return 57;
        case '\r': case '\n': return 28;
        case '\t': return 15;
        default: return 0;
    }
}

static void handle_nadp_input(Bridge *b, uint8_t type, const uint8_t *payload, uint32_t len) {
    if (type == 0x03 && len == 10 && b->vp && b->buf_w > 0 && b->buf_h > 0) {
        uint16_t x = get_u16(payload);
        uint16_t y = get_u16(payload + 2);
        uint8_t kind = payload[4];
        uint8_t btn = payload[5];
        int16_t sy = (int16_t)get_u16(payload + 8);
        uint32_t t = now_ms();
        vp_motion_absolute(b->vp, t, x, y, b->buf_w, b->buf_h);
        if (kind == 1 || kind == 2) {
            uint32_t evbtn = (btn == 1) ? 0x111 : (btn == 2 ? 0x112 : 0x110);
            vp_button(b->vp, t, evbtn, kind == 1 ? 1 : 0);
        } else if (kind == 3 && sy != 0) {
            vp_axis(b->vp, t, 0, wl_fixed_from_int(sy > 0 ? -15 : 15));
        }
        vp_frame(b->vp);
        wl_display_flush(b->display);
    } else if (type == 0x04 && len == 8 && b->vk) {
        uint16_t mac_kc = get_u16(payload);
        uint32_t scalar = get_u32(payload + 2);
        uint32_t is_down = payload[6] ? 1 : 0;
        uint8_t mods = payload[7];
        int need_shift = 0;
        uint32_t evk = map_evdev_key(mac_kc, scalar, &need_shift);
        if (evk != 0) {
            uint32_t xkb_mods = 0;
            if ((mods & 1) || need_shift) xkb_mods |= 1; /* Shift */
            if (mods & 2) xkb_mods |= 4;  /* Control */
            if (mods & 4) xkb_mods |= 8;  /* Mod1/Alt */
            if (mods & 8) xkb_mods |= 64; /* Mod4/Super */
            vk_modifiers(b->vk, is_down ? xkb_mods : 0, 0, 0, 0);
            vk_key(b->vk, now_ms(), evk, is_down);
            wl_display_flush(b->display);
        }
    } else if (type == 0x07 && len == 8) {
        send_packet(b->sock_fd, 0x08, payload, 8);
    }
}

static void setup_virtual_keyboard(Bridge *b) {
    if (!b->vk_mgr || !b->seat) return;
    b->vk = vk_create(b->vk_mgr, b->seat);
    if (!b->vk) return;
    size_t klen = strlen(kMinimalXKBKeymap) + 1;
    int fd = create_shm_fd(klen);
    if (fd < 0) return;
    void *p = mmap(NULL, klen, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (p != MAP_FAILED) {
        memcpy(p, kMinimalXKBKeymap, klen);
        munmap(p, klen);
        vk_keymap(b->vk, 1 /* XKB_V1 */, fd, (uint32_t)klen);
    }
    close(fd);
}

static int send_captured_frame(Bridge *b) {
    if (!b->shm_data || !b->bgra || b->buf_w == 0 || b->buf_h == 0) return 0;

    if (!b->hello_sent) {
        const uint8_t magic[5] = {'N', 'A', 'D', 'P', 1};
        if (send_all(b->sock_fd, magic, 5) < 0) return -1;
        char hello[256];
        snprintf(hello, sizeof(hello),
                 "{\"sessionName\":\"%s\",\"width\":%u,\"height\":%u,\"kind\":\"wayland\"}",
                 b->session_name, b->buf_w, b->buf_h);
        if (send_packet(b->sock_fd, 0x01, (const uint8_t *)hello, (uint32_t)strlen(hello)) < 0) return -1;
        b->hello_sent = 1;
    }

    int y_invert = (b->frame_flags & 1) != 0;
    int swap_rb = (b->buf_fmt == 0x34324258 || b->buf_fmt == 0x34324241); /* XBGR8888 / ABGR8888 */
    for (uint32_t y = 0; y < b->buf_h; y++) {
        uint32_t sy = y_invert ? (b->buf_h - 1 - y) : y;
        const uint8_t *src = (const uint8_t *)b->shm_data + (size_t)sy * b->buf_stride;
        uint8_t *dst = b->bgra + (size_t)y * b->buf_w * 4;
        if (swap_rb) {
            for (uint32_t x = 0; x < b->buf_w; x++) {
                dst[x * 4 + 0] = src[x * 4 + 2];
                dst[x * 4 + 1] = src[x * 4 + 1];
                dst[x * 4 + 2] = src[x * 4 + 0];
                dst[x * 4 + 3] = 0xFF;
            }
        } else {
            memcpy(dst, src, (size_t)b->buf_w * 4);
        }
    }

    if (b->frame_counter % 30 == 0 || memcmp(b->bgra, b->prev, b->raw_size) != 0) {
        memcpy(b->prev, b->bgra, b->raw_size);
        put_u16(b->pkt_buf + 0, 0);
        put_u16(b->pkt_buf + 2, 0);
        put_u16(b->pkt_buf + 4, (uint16_t)b->buf_w);
        put_u16(b->pkt_buf + 6, (uint16_t)b->buf_h);
        uLongf clen = b->comp_bound;
        if (compress2(b->pkt_buf + 9, &clen, b->bgra, (uLong)b->raw_size, Z_BEST_SPEED) == Z_OK) {
            b->pkt_buf[8] = 1; /* zlibBGRA */
            if (send_packet(b->sock_fd, 0x02, b->pkt_buf, (uint32_t)(9 + clen)) < 0) return -1;
        }
    }
    b->frame_counter++;
    return 0;
}

int main(int argc, char **argv) {
    const char *wl_disp = getenv("WAYLAND_DISPLAY");
    const char *host = "host.docker.internal";
    const char *port = "7770";
    const char *session_name = "wayland";

    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--display") && i + 1 < argc) wl_disp = argv[++i];
        else if (!strcmp(argv[i], "--host") && i + 1 < argc) host = argv[++i];
        else if (!strcmp(argv[i], "--port") && i + 1 < argc) port = argv[++i];
        else if (!strcmp(argv[i], "--name") && i + 1 < argc) session_name = argv[++i];
        else if (!strcmp(argv[i], "--help") || !strcmp(argv[i], "-h")) {
            fprintf(stderr, "Usage: noaqua-wayland-bridge [--display wayland-1] [--host HOST] [--port 7770] [--name NAME]\n");
            return 0;
        }
    }

    Bridge b;
    memset(&b, 0, sizeof(b));
    b.session_name = session_name;
    b.sock_fd = -1;

    b.display = wl_display_connect(wl_disp);
    if (!b.display) {
        fprintf(stderr, "Failed to connect to Wayland display %s\n", wl_disp ? wl_disp : "(default)");
        return 1;
    }

    b.registry = wl_display_get_registry(b.display);
    wl_registry_add_listener(b.registry, &reg_listener, &b);
    wl_display_roundtrip(b.display);
    wl_display_roundtrip(b.display);

    if (!b.shm || !b.output || !b.sc_mgr) {
        fprintf(stderr, "Wayland compositor missing required globals (shm=%p output=%p screencopy=%p)\n",
                (void *)b.shm, (void *)b.output, (void *)b.sc_mgr);
        wl_display_disconnect(b.display);
        return 1;
    }

    if (b.vp_mgr && b.seat) {
        b.vp = vp_create(b.vp_mgr, b.seat);
    }
    setup_virtual_keyboard(&b);
    wl_display_roundtrip(b.display);

    b.sock_fd = connect_tcp(host, port);
    if (b.sock_fd < 0) {
        fprintf(stderr, "Failed to connect to noAqua at %s:%s\n", host, port);
        wl_display_disconnect(b.display);
        return 1;
    }
    int flags = fcntl(b.sock_fd, F_GETFL, 0);
    fcntl(b.sock_fd, F_SETFL, flags | O_NONBLOCK);

    int wl_fd = wl_display_get_fd(b.display);
    uint8_t rx_buf[65536];
    size_t rx_len = 0;

    while (1) {
        if (!b.frame_pending) {
            if (b.cur_frame) { sc_frame_destroy(b.cur_frame); b.cur_frame = NULL; }
            b.frame_ready = 0;
            b.frame_failed = 0;
            b.frame_flags = 0;
            b.frame_pending = 1;
            b.cur_frame = sc_capture_output(b.sc_mgr, 1, b.output);
            wl_proxy_add_listener((struct wl_proxy *)b.cur_frame, (void (**)(void))&sc_listener, &b);
            wl_display_flush(b.display);
        }

        struct pollfd pfds[2] = {
            { .fd = wl_fd, .events = POLLIN },
            { .fd = b.sock_fd, .events = POLLIN }
        };
        int pr = poll(pfds, 2, 16);
        if (pr < 0 && errno != EINTR) break;

        if (pfds[0].revents & POLLIN) {
            if (wl_display_dispatch(b.display) < 0) break;
        } else {
            wl_display_dispatch_pending(b.display);
        }

        if (pfds[1].revents & (POLLIN | POLLHUP | POLLERR)) {
            ssize_t r = recv(b.sock_fd, rx_buf + rx_len, sizeof(rx_buf) - rx_len, 0);
            if (r == 0) break;
            if (r > 0) {
                rx_len += (size_t)r;
                while (rx_len >= 5) {
                    uint8_t mtype = rx_buf[0];
                    uint32_t mlen = get_u32(rx_buf + 1);
                    if (rx_len < 5 + mlen) break;
                    handle_nadp_input(&b, mtype, rx_buf + 5, mlen);
                    size_t rem = rx_len - (5 + mlen);
                    if (rem > 0) memmove(rx_buf, rx_buf + 5 + mlen, rem);
                    rx_len = rem;
                }
            }
        }

        if (b.frame_ready) {
            if (send_captured_frame(&b) < 0) break;
            b.frame_ready = 0;
            struct timespec ts = {0, 16666667};
            nanosleep(&ts, NULL);
        } else if (b.frame_failed) {
            struct timespec ts = {0, 100000000};
            nanosleep(&ts, NULL);
        }
    }

    if (b.cur_frame) sc_frame_destroy(b.cur_frame);
    free_shm(&b);
    free(b.bgra); free(b.prev); free(b.pkt_buf);
    if (b.sock_fd >= 0) close(b.sock_fd);
    wl_display_disconnect(b.display);
    return 0;
}
"""#
}
