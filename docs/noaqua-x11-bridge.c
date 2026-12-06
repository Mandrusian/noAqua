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
