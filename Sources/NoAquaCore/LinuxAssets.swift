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
  noaqua startwayland <compositor_cmd> [--host HOST] [--port PORT]
  noaqua connect [--display :99] [--host HOST] [--port PORT]
  noaqua install-deps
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
  mgr="$(detect_pkg_mgr)"
  case "$mgr" in
    apk)
      apk add --no-cache xvfb x11vnc xterm i3wm openbox mesa-dri-gallium font-dejavu dbus \
        gcc musl-dev libx11-dev libxext-dev libxtst-dev zlib-dev curl || true
      ;;
    apt)
      apt-get update && apt-get install -y xvfb x11vnc xterm i3 dbus-x11 \
        gcc libx11-dev libxext-dev libxtst-dev zlib1g-dev curl
      ;;
    pacman)
      pacman -Sy --noconfirm xorg-server-xvfb x11vnc xterm i3-wm gcc libx11 libxext libxtst zlib curl
      ;;
    dnf)
      dnf install -y xorg-x11-server-Xvfb x11vnc xterm i3 gcc libX11-devel libXext-devel libXtst-devel zlib-devel curl
      ;;
    *)
      echo "Unsupported package manager. Install Xvfb, x11vnc (or build noaqua-x11-bridge), and a WM." >&2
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
    echo "Usage: noaqua startwayland <compositor_cmd>" >&2
    exit 1
  fi
  if ! command -v wayvnc >/dev/null 2>&1; then
    echo "wayvnc not found; install wayvnc for reverse VNC Wayland streaming." >&2
    exit 1
  fi
  export WLR_BACKENDS="${WLR_BACKENDS:-headless}"
  export WLR_LIBINPUT_NO_DEVICES=1
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg-noaqua}"
  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR"
  sh -c "$comp_cmd" >/tmp/noaqua-wayland.log 2>&1 &
  COMP_PID=$!
  trap 'kill "$COMP_PID" 2>/dev/null || true' EXIT INT TERM
  sleep 0.8
  exec wayvnc --output=HEADLESS-1 127.0.0.1 5900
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
    install_deps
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
    if (type == 0x03 && len == 10) {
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
    } else if (type == 0x04 && len == 8) {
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
    } else if (type == 0x07 && len == 8) {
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
                    pkt_buf[8] = 1;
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
}
