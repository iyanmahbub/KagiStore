#include "kagi_native_sign.h"
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static _Thread_local char g_err[512];

const char *kagi_native_sign_last_error(void) { return g_err; }

void kagi_native_sign_set_error(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(g_err, sizeof g_err, fmt, ap);
    va_end(ap);
}

void kagi_native_sign_buf_init(kagi_native_sign_buf *b) { b->data = NULL; b->len = 0; b->cap = 0; }

void kagi_native_sign_buf_free(kagi_native_sign_buf *b) { free(b->data); kagi_native_sign_buf_init(b); }

int kagi_native_sign_buf_reserve(kagi_native_sign_buf *b, size_t extra) {
    if (b->len + extra <= b->cap) return 0;
    size_t nc = b->cap ? b->cap : 256;
    while (nc < b->len + extra) nc *= 2;
    uint8_t *p = realloc(b->data, nc);
    if (!p) { kagi_native_sign_set_error("out of memory"); return -1; }
    b->data = p;
    b->cap = nc;
    return 0;
}

int kagi_native_sign_buf_append(kagi_native_sign_buf *b, const void *p, size_t n) {
    if (!n) return 0;
    if (kagi_native_sign_buf_reserve(b, n)) return -1;
    memcpy(b->data + b->len, p, n);
    b->len += n;
    return 0;
}

int kagi_native_sign_buf_byte(kagi_native_sign_buf *b, uint8_t v) { return kagi_native_sign_buf_append(b, &v, 1); }

int kagi_native_sign_buf_be32(kagi_native_sign_buf *b, uint32_t v) {
    uint8_t t[4] = { v >> 24, v >> 16, v >> 8, v };
    return kagi_native_sign_buf_append(b, t, 4);
}

int kagi_native_sign_buf_be64(kagi_native_sign_buf *b, uint64_t v) {
    return kagi_native_sign_buf_be32(b, (uint32_t)(v >> 32)) || kagi_native_sign_buf_be32(b, (uint32_t)v);
}

int kagi_native_sign_buf_str(kagi_native_sign_buf *b, const char *s) { return kagi_native_sign_buf_append(b, s, strlen(s)); }

int kagi_native_sign_buf_fill(kagi_native_sign_buf *b, uint8_t v, size_t n) {
    if (kagi_native_sign_buf_reserve(b, n)) return -1;
    memset(b->data + b->len, v, n);
    b->len += n;
    return 0;
}

int kagi_native_sign_read_file(const char *path, kagi_native_sign_buf *out) {
    FILE *f = fopen(path, "rb");
    if (!f) { kagi_native_sign_set_error("cannot open %s", path); return -1; }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    kagi_native_sign_buf_init(out);
    if (n < 0 || kagi_native_sign_buf_reserve(out, (size_t)n + 1)) { fclose(f); return -1; }
    if (n && fread(out->data, 1, (size_t)n, f) != (size_t)n) {
        fclose(f);
        kagi_native_sign_buf_free(out);
        kagi_native_sign_set_error("cannot read %s", path);
        return -1;
    }
    out->len = (size_t)n;
    out->data[n] = 0;
    fclose(f);
    return 0;
}

int kagi_native_sign_write_file(const char *path, const void *p, size_t n) {
    FILE *f = fopen(path, "wb");
    if (!f) { kagi_native_sign_set_error("cannot create %s", path); return -1; }
    if (n && fwrite(p, 1, n, f) != n) { fclose(f); kagi_native_sign_set_error("cannot write %s", path); return -1; }
    fclose(f);
    return 0;
}
