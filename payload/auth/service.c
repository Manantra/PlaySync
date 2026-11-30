// SPDX-License-Identifier: GPL-3.0-or-later
// Isolated protocol-2 prototype; never selected by the production build.
#define main playsync_legacy_entry
#include "../playsync.c"
#undef main
#include "vendor/monocypher.h"
#include <fcntl.h>
#include <stdlib.h>
#include <sys/stat.h>
#if defined(__APPLE__)
#include <sys/random.h>
#else
#include <sys/sysctl.h>
#endif

#ifndef PLAYSYNC_KEY_FILE
#define PLAYSYNC_KEY_FILE "/data/playsync/auth-test.key"
#endif
#define KEY_SIZE 32
#define HEX_SIZE 64

static int hex_value(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}
static bool unhex(const char *in, uint8_t out[32]) {
    if (strlen(in) != HEX_SIZE) return false;
    for (size_t i = 0; i < KEY_SIZE; ++i) {
        int a = hex_value(in[2*i]), b = hex_value(in[2*i+1]);
        if (a < 0 || b < 0) return false;
        out[i] = (uint8_t)(a*16+b);
    }
    return true;
}
static void hex(const uint8_t in[32], char out[65]) {
    const char alphabet[] = "0123456789abcdef";
    for (size_t i = 0; i < KEY_SIZE; ++i) {
        out[2*i] = alphabet[in[i] >> 4];
        out[2*i+1] = alphabet[in[i] & 15];
    }
    out[64] = 0;
}
static bool load_key(uint8_t key[32]) {
    int fd = open(PLAYSYNC_KEY_FILE, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return false;
    struct stat st;
    char text[66] = {0};
    bool ok = false;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && !(st.st_mode & 077) &&
        (st.st_size == 64 || st.st_size == 65)) {
        ssize_t n = read(fd, text, sizeof(text));
        if (n == 64 || (n == 65 && text[64] == '\n')) {
            text[64] = 0;
            if (strlen(text) == 64) ok = unhex(text, key);
        }
    }
    close(fd);
    crypto_wipe(text, sizeof(text));
    return ok;
}
static bool random_bytes(uint8_t out[32]) {
#if defined(__APPLE__)
    return getentropy(out, 32) == 0;
#else
    // Use the kernel directly. The SDK's old arc4random implementation
    // can fall back to time/PID on entropy failure; never use that fallback.
    int mib[2] = {CTL_KERN, KERN_ARND};
    size_t size = 32;
    return sysctl(mib, 2, out, &size, NULL, 0) == 0 && size == 32;
#endif
}
static void mac_init(crypto_blake2b_ctx *ctx, const uint8_t key[32],
                     const char *label, const uint8_t client[32],
                     const uint8_t server[32], const char *command) {
    crypto_blake2b_keyed_init(ctx, 32, key, 32);
    crypto_blake2b_update(ctx, (const uint8_t *)label, strlen(label)+1);
    crypto_blake2b_update(ctx, client, 32);
    crypto_blake2b_update(ctx, server, 32);
    crypto_blake2b_update(ctx, (const uint8_t *)command, strlen(command)+1);
}
static void proof(uint8_t tag[32], const uint8_t key[32], const char *label,
                  const uint8_t client[32], const uint8_t server[32], const char *command) {
    crypto_blake2b_ctx ctx;
    mac_init(&ctx, key, label, client, server, command);
    crypto_blake2b_final(&ctx, tag);
    crypto_wipe(&ctx, sizeof(ctx));
}
static void authenticated_reply(int fd, struct session *s, const uint8_t key[32]) {
    char line[160], server_hex[65], tag_hex[65];
    uint8_t client[32], server[32], tag[32], received[32];
    if (!read_command(fd, line, sizeof(line)) || strncmp(line, "AUTH2 ", 6)) return;
    char *command = strchr(line+6, ' ');
    if (!command) return;
    *command++ = 0;
    if ((strcmp(command, "STATUS") && strcmp(command, "META")) ||
        !unhex(line+6, client) || !random_bytes(server)) return;
    // Keep command storage separate from the next received line.
    char cmd[8];
    strcpy(cmd, command);
    proof(tag, key, "PlaySync/2/server", client, server, cmd);
    hex(server, server_hex);
    hex(tag, tag_hex);
    char challenge[160];
    int n = snprintf(challenge, sizeof(challenge), "CHALLENGE2 %s %s\n", server_hex, tag_hex);
    long long now = monotonic_ms();
    if (now < 0 || n <= 0 || (size_t)n >= sizeof(challenge) ||
        !write_all(fd, challenge, (size_t)n, now+1000)) return;
    if (!read_command(fd, line, sizeof(line)) || strncmp(line, "PROOF2 ", 7) ||
        !unhex(line+7, received)) return;
    proof(tag, key, "PlaySync/2/client", client, server, cmd);
    if (crypto_verify32(tag, received) != 0) return;

    sample(s);
    char header[256];
    long elapsed = s->app < 0 ? 0 : (long)(now_seconds()-s->since);
    if (elapsed < 0) elapsed = 0;
    n = snprintf(header, sizeof(header),
        "{\"protocol\":1,\"payload\":\"PlaySync\",\"version\":\"2.0.0-test\","
        "\"state\":\"%s\",\"title_id\":\"%s\",\"elapsed\":%ld}\n",
        s->app < 0 ? "idle" : "game", s->title, elapsed);
    if (n <= 0 || (size_t)n >= sizeof(header)) return;
    uint8_t *body = NULL;
    size_t body_size = 0;
    if (!strcmp(cmd, "META") && s->app >= 0) {
        char path[1024];
        int len = snprintf(path, sizeof(path), PLAYSYNC_METADATA_ROOT "/%s/param.json", s->title);
        FILE *f = len > 0 && (size_t)len < sizeof(path) ? fopen(path, "rb") : NULL;
        if (f) {
            if (!fseek(f, 0, SEEK_END)) {
                long size = ftell(f);
                if (size > 0 && size <= MAX_METADATA && !fseek(f, 0, SEEK_SET)) {
                    body = malloc((size_t)size);
                    if (body && fread(body, 1, (size_t)size, f) == (size_t)size)
                        body_size = (size_t)size;
                }
            }
            fclose(f);
        }
    }
    uint32_t size = htonl((uint32_t)n + (uint32_t)body_size);
    crypto_blake2b_ctx ctx;
    mac_init(&ctx, key, "PlaySync/2/response", client, server, cmd);
    crypto_blake2b_update(&ctx, (const uint8_t *)&size, sizeof(size));
    crypto_blake2b_update(&ctx, (const uint8_t *)header, (size_t)n);
    if (body_size) crypto_blake2b_update(&ctx, body, body_size);
    crypto_blake2b_final(&ctx, tag);
    crypto_wipe(&ctx, sizeof(ctx));
    now = monotonic_ms();
    if (now >= 0 && write_all(fd, &size, sizeof(size), now+2000) &&
        write_all(fd, header, (size_t)n, now+2000) &&
        (!body_size || write_all(fd, body, body_size, now+2000)))
        write_all(fd, tag, sizeof(tag), now+2000);
    free(body);
}

int main(void) {
    uint8_t key[32], entropy[32];
    struct in_addr allowed = {0};
    bool restricted = false;
    if (!load_key(key) || !random_bytes(entropy) || !load_peer(&allowed, &restricted)) {
        crypto_wipe(key, sizeof(key));
        return 1;
    }
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    if (listener < 0) { crypto_wipe(key, sizeof(key)); return 1; }
    int yes = 1;
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_port = htons(PLAYSYNC_PORT);
    address.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(listener, (struct sockaddr *)&address, sizeof(address)) || listen(listener, 4)) {
        close(listener); crypto_wipe(key, sizeof(key)); return 1;
    }
    struct session s = {.app = -1};
    const time_t started = now_seconds();
    for (;;) {
        if (PLAYSYNC_TEST_SECONDS && now_seconds()-started >= PLAYSYNC_TEST_SECONDS) break;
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
            authenticated_reply(client, &s, key);
        }
        close(client);
    }
    close(listener);
    crypto_wipe(key, sizeof(key));
    return PLAYSYNC_TEST_SECONDS ? 0 : 1;
}
