// SPDX-License-Identifier: GPL-3.0-or-later
// PlaySync console-side presence service.
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#ifndef PLAYSYNC_PORT
#define PLAYSYNC_PORT 8001
#endif
#ifndef PLAYSYNC_METADATA_ROOT
#define PLAYSYNC_METADATA_ROOT "/user/appmeta"
#endif
#ifndef PLAYSYNC_PEER_FILE
#define PLAYSYNC_PEER_FILE "/data/playsync/allowed-peer"
#endif
#ifndef PLAYSYNC_TEST_SECONDS
#define PLAYSYNC_TEST_SECONDS 0
#endif
#define TITLE_SIZE 32
#define MAX_METADATA (1024 * 1024)

int sceSystemServiceGetAppIdOfRunningBigApp(void);
int sceSystemServiceGetAppTitleId(int app_id, char *title_id);

struct session {
    int app;
    char title[TITLE_SIZE];
    time_t since;
};

static time_t now_seconds(void) {
    struct timespec t;
    return clock_gettime(CLOCK_MONOTONIC, &t) == 0 ? t.tv_sec : 0;
}

static bool valid_title(const char *id) {
    size_t n = strnlen(id, TITLE_SIZE);
    if (!n || n >= TITLE_SIZE) return false;
    for (size_t i = 0; i < n; ++i) {
        char c = id[i];
        if (!((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
              (c >= 'a' && c <= 'z') || c == '_' || c == '-')) return false;
    }
    return true;
}

static void sample(struct session *s) {
    int app = sceSystemServiceGetAppIdOfRunningBigApp();
    char title[TITLE_SIZE] = {0};
    if (app < 0 || sceSystemServiceGetAppTitleId(app, title) != 0 ||
        !valid_title(title)) {
        app = -1;
        title[0] = '\0';
    }
    if (app != s->app || strcmp(title, s->title)) {
        s->app = app;
        memcpy(s->title, title, sizeof(s->title));
        s->since = now_seconds();
    }
}

static long long monotonic_ms(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t) != 0) return -1;
    return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static bool write_all(int fd, const void *data, size_t size, long long deadline) {
    const char *p = data;
    while (size) {
        long long now = monotonic_ms();
        if (now < 0 || now >= deadline) return false;
        struct pollfd wait = {.fd = fd, .events = POLLOUT};
        if (poll(&wait, 1, (int)(deadline - now)) <= 0) return false;
        ssize_t n = send(fd, p, size, MSG_NOSIGNAL | MSG_DONTWAIT);
        if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        if (n <= 0) return false;
        p += n;
        size -= (size_t)n;
    }
    return true;
}

static bool local_peer(const struct sockaddr_in *peer) {
    uint32_t ip = ntohl(peer->sin_addr.s_addr);
    return (ip >> 24) == 10 || (ip >> 20) == 0xac1 ||
           (ip >> 16) == 0xc0a8 || (ip >> 24) == 127;
}

// Optional single-peer restriction. Missing file preserves the LAN-only
// default; malformed or unreadable configuration fails closed.
static bool load_peer(struct in_addr *allowed, bool *restricted) {
    *restricted = false;
    FILE *file = fopen(PLAYSYNC_PEER_FILE, "rb");
    if (!file) return errno == ENOENT;
    char text[64];
    size_t n = fread(text, 1, sizeof(text) - 1, file);
    bool valid = !ferror(file) && feof(file);
    fclose(file);
    if (!valid || !n || memchr(text, 0, n)) return false;
    while (n && (text[n - 1] == '\n' || text[n - 1] == '\r')) --n;
    text[n] = 0;
    if (inet_pton(AF_INET, text, allowed) != 1) return false;
    struct sockaddr_in peer = {.sin_addr = *allowed};
    if (!local_peer(&peer)) return false;
    *restricted = true;
    return true;
}

// One short request per connection. The deadline also limits slow clients.
static bool read_command(int fd, char *command, size_t capacity) {
    struct timespec start, current;
    if (clock_gettime(CLOCK_MONOTONIC, &start) != 0) return false;
    size_t used = 0;
    while (used + 1 < capacity) {
        if (clock_gettime(CLOCK_MONOTONIC, &current) != 0) return false;
        long elapsed = (current.tv_sec - start.tv_sec) * 1000L +
                       (current.tv_nsec - start.tv_nsec) / 1000000L;
        if (elapsed >= 1000) return false;
        struct pollfd p = {.fd = fd, .events = POLLIN};
        if (poll(&p, 1, (int)(1000 - elapsed)) <= 0) return false;
        char c;
        if (recv(fd, &c, 1, 0) != 1) return false;
        if (c == '\n') {
            command[used] = '\0';
            return true;
        }
        if (c < 32 || c > 126) return false;
        command[used++] = c;
    }
    return false;
}

static void reply(int fd, struct session *s) {
    char request[64];
    if (!read_command(fd, request, sizeof(request))) return;
    long long now = monotonic_ms();
    if (now < 0) return;
    long long deadline = now + 2000;
    bool metadata = !strcmp(request, "META");
    if (!metadata && strcmp(request, "STATUS")) {
        const char msg[] = "{\"protocol\":1,\"error\":\"unknown command\"}\n";
        write_all(fd, msg, sizeof(msg) - 1, deadline);
        return;
    }
    sample(s);
    char header[256];
    long elapsed = s->app < 0 ? 0 : (long)(now_seconds() - s->since);
    if (elapsed < 0) elapsed = 0;
    int count = snprintf(header, sizeof(header),
        "{\"protocol\":1,\"payload\":\"PlaySync\",\"version\":\"1.1.0\","
        "\"state\":\"%s\",\"title_id\":\"%s\",\"elapsed\":%ld}\n",
        s->app < 0 ? "idle" : "game", s->title, elapsed);
    if (count <= 0 || (size_t)count >= sizeof(header) ||
        !write_all(fd, header, (size_t)count, deadline) || !metadata || s->app < 0) return;

    char path[1024];
    int len = snprintf(path, sizeof(path), PLAYSYNC_METADATA_ROOT "/%s/param.json", s->title);
    if (len <= 0 || (size_t)len >= sizeof(path)) return;
    FILE *file = fopen(path, "rb");
    if (!file) return;
    // Never serve files beyond the known metadata size limit.
    if (fseek(file, 0, SEEK_END) != 0) { fclose(file); return; }
    long length = ftell(file);
    if (length <= 0 || length > MAX_METADATA || fseek(file, 0, SEEK_SET) != 0) {
        fclose(file);
        return;
    }
    char chunk[4096];
    size_t remaining = (size_t)length;
    while (remaining) {
        size_t count = remaining < sizeof(chunk) ? remaining : sizeof(chunk);
        size_t n = fread(chunk, 1, count, file);
        if (!n || !write_all(fd, chunk, n, deadline)) break;
        remaining -= n;
    }
    fclose(file);
}

int main(void) {
    struct in_addr allowed = {0};
    bool restricted = false;
    if (!load_peer(&allowed, &restricted)) return 1;
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    if (listener < 0) return 1;
    int yes = 1;
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_port = htons(PLAYSYNC_PORT);
    address.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(listener, (struct sockaddr *)&address, sizeof(address)) ||
        listen(listener, 4)) {
        close(listener);
        return 1;
    }
    struct session s = {.app = -1};
    const time_t started = now_seconds();
    for (;;) {
        if (PLAYSYNC_TEST_SECONDS && now_seconds() - started >= PLAYSYNC_TEST_SECONDS) break;
        sample(&s);
        struct pollfd p = {.fd = listener, .events = POLLIN};
        int ready = poll(&p, 1, 500);
        if (ready < 0 && errno != EINTR) break;
        if (ready <= 0 || !(p.revents & POLLIN)) continue;
        struct sockaddr_in peer = {0};
        socklen_t len = sizeof(peer);
        int client = accept(listener, (struct sockaddr *)&peer, &len);
        if (client < 0) continue;
        if (local_peer(&peer) && (!restricted || peer.sin_addr.s_addr == allowed.s_addr)) {
            struct timeval timeout = {.tv_sec = 1, .tv_usec = 0};
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
            reply(client, &s);
        }
        close(client);
    }
    close(listener);
    return PLAYSYNC_TEST_SECONDS ? 0 : 1;
}
